#!/usr/bin/env bash
# Re-vendors terraform/policies/lbc-iam-policy.json from the controller release
# matching the chart version you install.
#
#   ./scripts/refresh-lbc-policy.sh v3.7.1
#
# Only needed if you change CHART_VERSION in install-lbc.sh.
set -euo pipefail

TAG="${1:?usage: $0 <controller tag>   e.g. v3.7.1}"
cd "$(dirname "$0")/.."

URL="https://raw.githubusercontent.com/kubernetes-sigs/aws-load-balancer-controller/${TAG}/docs/install/iam_policy.json"
echo "==> $URL"
curl -fsSL "$URL" -o terraform/policies/lbc-iam-policy.json

python3 -c "import json;p=json.load(open('terraform/policies/lbc-iam-policy.json'));print('statements:',len(p['Statement']))"
echo "Updated. Commit the file and re-run terraform apply."
