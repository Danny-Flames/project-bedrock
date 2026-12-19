#!/usr/bin/env bash
# Builds and starts the AWS Emulator container, and waits until it has written
# its credentials and CA certificate.
#
#   ./scripts/emulator-up.sh
#
# Works the same in Git Bash on Windows, in WSL, on macOS and on Linux. The
# difference it papers over is explained below.
set -euo pipefail

cd "$(dirname "$0")/.."

NAME=aws-emulator
PORT=9297

# cygpath exists only on Windows (Git Bash / MSYS). Everywhere else a POSIX
# path IS the native path, so this is a no-op. -m gives C:/Users/you rather
# than C:\Users\you, which both Docker and bash handle without escaping.
winpath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

info() { printf '\033[0;36m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[0;31mERROR\033[0m %s\n' "$*" >&2; exit 1; }

command -v docker >/dev/null || fail "docker is not on PATH. Is Docker Desktop running?"
docker info >/dev/null 2>&1 || fail "cannot talk to the Docker daemon. Start Docker Desktop and try again."

EMU_DIR="$HOME/.aws/emulator"
mkdir -p "$EMU_DIR"
HOST_DIR="$(winpath "$EMU_DIR")"

info "Emulator data directory"
echo "    bash sees:   $EMU_DIR"
echo "    docker gets: $HOST_DIR"

info "Building the image (first run pulls Amazon Linux, so give it a minute)"
docker build -t "$NAME" emulator/

docker rm -f "$NAME" >/dev/null 2>&1 || true

# --- Why this is not the command in the brief ------------------------------
#
# The brief runs:
#
#   -e HOME="$HOME" -v "$HOME/.aws/emulator:$HOME/.aws/emulator"
#
# so that the path is identical inside and outside the container. That is
# correct on Linux and macOS, and it breaks in Git Bash.
#
# In Git Bash $HOME is /c/Users/you. MSYS rewrites anything that looks like an
# absolute POSIX path on its way to a native program, so Docker receives
# HOME=C:/Users/you. The container is Linux. It would dutifully create a
# directory literally called "C:" at its own root and write the credentials
# into C:/Users/you/.aws/emulator/9297/ *inside the container* - which is not
# the mount, so nothing ever appears on your machine, and the rehearsal fails
# with "no CA bundle" on a directory you can see is there.
#
# Giving the container a real Linux HOME and mounting the host directory onto
# it produces the same result everywhere. MSYS_NO_PATHCONV=1 stops MSYS
# touching the -v argument, which already holds a native path.
info "Starting the container"
MSYS_NO_PATHCONV=1 docker run --rm -d --name "$NAME" --memory=2g \
  -p "127.0.0.1:${PORT}:${PORT}" \
  -e HOME=/root \
  -v "${HOST_DIR}:/root/.aws/emulator" \
  "$NAME" -p "$PORT" --telemetry off

info "Waiting for the emulator to write its credentials"
for i in $(seq 1 45); do
  if [ -f "$EMU_DIR/$PORT/ca.pem" ] && [ -f "$EMU_DIR/$PORT/emulator_credentials" ]; then
    printf '\033[0;32m  ready\033[0m  %s\n' "$EMU_DIR/$PORT/"
    ls -la "$EMU_DIR/$PORT/"
    echo
    echo "Now run:  ./scripts/rehearse-on-emulator.sh"
    exit 0
  fi
  sleep 2
done

echo
fail "the emulator never wrote $EMU_DIR/$PORT/ca.pem

Last 30 lines of the container log:
$(docker logs "$NAME" 2>&1 | tail -30)"
