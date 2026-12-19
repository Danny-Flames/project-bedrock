#!/usr/bin/env bash
# Stage 1: apply the whole Terraform configuration to the local AWS Emulator,
# twice, and save the evidence the grader reads.
#
#   ./scripts/rehearse-on-emulator.sh
#
# Costs nothing and touches no real AWS resource. Start the emulator first:
#
#   ./scripts/emulator-up.sh
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$PWD"

info() { printf '\033[0;36m==>\033[0m %s\n' "$*"; }
fail() { printf '\033[0;31mERROR\033[0m %s\n' "$*" >&2; exit 1; }

# cygpath exists only on Windows (Git Bash / MSYS). The AWS CLI and Terraform
# are native Win32 programs there: handed /c/Users/you/... they report a file
# that is plainly present as missing. -m yields C:/Users/you/..., which works
# in bash and in a native program, and which MSYS will not rewrite again
# because it does not begin with a slash.
winpath() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

EMU="$HOME/.aws/emulator/9297"

# --- Point this shell at the emulator -------------------------------------
#
# Unsetting the real credentials FIRST is the important part. If any of these
# survive, a service without an endpoint override reaches real AWS with real
# credentials.
unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE

export AWS_ENDPOINT_URL=https://127.0.0.1:9297
export AWS_SHARED_CREDENTIALS_FILE="$(winpath "$EMU/emulator_credentials")"
export AWS_CONFIG_FILE="$(winpath "$EMU/config")"
export AWS_CA_BUNDLE="$(winpath "$EMU/ca.pem")"
export AWS_REGION=us-east-1
export AWS_EC2_METADATA_DISABLED=true
export AWS_DISABLE_HOST_PREFIX_INJECTION=true

[ -f "$EMU/ca.pem" ] || fail "no CA bundle at $EMU/ca.pem - run ./scripts/emulator-up.sh first"

info "Checking the identity (must be account 000000000000)"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
echo "    account: $ACCOUNT"
[ "$ACCOUNT" = "000000000000" ] || fail "got account $ACCOUNT - this shell is NOT pointed at the emulator. Stop."

# --- Local backend override ------------------------------------------------
#
# backend.tf points at S3. Terraform merges any *_override.tf over the main
# configuration, so this file replaces the backend with a local one for the
# rehearsal only. It is gitignored (EMU-05).
info "Writing terraform/emulator_override.tf"
cat > terraform/emulator_override.tf <<'OVERRIDE'
terraform {
  backend "local" {
    path = "emulator.tfstate"
  }
}
OVERRIDE

cd terraform

# Separate plugin directory so the rehearsal's init does not disturb the real
# one, and a stale emulator state does not leak into the next run.
export TF_DATA_DIR=.terraform-emulator
rm -f emulator.tfstate emulator.tfstate.backup

mkdir -p "$ROOT/evidence"

# Passed explicitly rather than left to pathexpand("~"). terraform.exe on
# Windows may be handed either a POSIX HOME by Git Bash or a Windows one by
# Windows, and only one of those opens. Everywhere else winpath is a no-op and
# this is the same string pathexpand would have produced.
EMU_VARS=(
  -var "emulator_ca_bundle=$(winpath "$EMU/ca.pem")"
  -var "emulator_credentials_file=$(winpath "$EMU/emulator_credentials")"
)

info "terraform init"
terraform init -input=false

info "terraform apply (to the emulator)"
terraform apply -auto-approve -var-file=emulator.tfvars "${EMU_VARS[@]}" -no-color \
  | tee "$ROOT/evidence/emulator-apply.txt"

info "terraform plan (must be a no-op)"
terraform plan -var-file=emulator.tfvars "${EMU_VARS[@]}" -no-color \
  | tee "$ROOT/evidence/emulator-replan.txt"

# --- Put the real backend back ---------------------------------------------
#
# This matters more than it looks. emulator_override.tf replaces the S3 backend
# with a local one, and Terraform applies override files to EVERY command in
# this directory - not just the ones run by this script.
#
# Left behind, the next `terraform init` for the real AWS apply would silently
# use a local state file instead of S3. The apply would appear to work, the
# state would never reach the bucket, and the following session would plan
# against an empty state and try to create all 60 resources again.
#
# The script writes this file fresh on every run, so deleting it here costs
# nothing.
cd "$ROOT"
rm -f terraform/emulator_override.tf

# --- Check the evidence says what it must ---------------------------------
echo
grep -q "Apply complete!"       evidence/emulator-apply.txt  || fail "EMU-03: apply did not complete"
grep -q "project-bedrock-cluster" evidence/emulator-apply.txt || fail "EMU-03: cluster name not mentioned in the apply log"
grep -q "No changes."           evidence/emulator-replan.txt || fail "EMU-04: the re-plan is not clean - the config is not idempotent"

printf '\033[0;32mPASS\033[0m EMU-03 and EMU-04. Commit both files under evidence/.\n'
echo
echo "Reminder: emulator state is lost when the container stops. This script"
echo "deletes emulator.tfstate on every run, so just run it again next time."
