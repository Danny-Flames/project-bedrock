#!/usr/bin/env bash
# Run this before the first REAL terraform init/apply. It checks the handful of
# things that make the difference between an 11-minute apply and an evening.
#
#   ./scripts/preflight-real-apply.sh
set -uo pipefail
cd "$(dirname "$0")/.."

PASS=0; FAIL=0
ok() { printf '\033[0;32m  ok  \033[0m %s\n' "$*"; PASS=$((PASS+1)); }
no() { printf '\033[0;31m FAIL \033[0m %s\n' "$*"; FAIL=$((FAIL+1)); }

# 1. The emulator override must be gone. If it is still here, `terraform init`
#    quietly uses a LOCAL state file instead of S3 - the apply looks fine, the
#    state never reaches the bucket, and next session plans against nothing and
#    tries to build all 60 resources again.
[ -f terraform/emulator_override.tf ] \
  && no "terraform/emulator_override.tf still exists - delete it before init" \
  || ok "no emulator override (the real S3 backend will be used)"

# 2. Any emulator env vars still exported would send this apply at 127.0.0.1.
LEAK=""
for v in AWS_ENDPOINT_URL AWS_CA_BUNDLE AWS_SHARED_CREDENTIALS_FILE AWS_CONFIG_FILE; do
  [ -n "${!v:-}" ] && LEAK="$LEAK $v"
done
[ -n "$LEAK" ] \
  && no "emulator variables still set in this shell:$LEAK - open a NEW Git Bash window" \
  || ok "no emulator variables in this shell"

# 3. Real credentials, real account.
ACCOUNT=$(aws sts get-caller-identity --query Account --output text 2>/dev/null)
case "$ACCOUNT" in
  ""|None)       no "aws sts get-caller-identity failed - no credentials" ;;
  000000000000)  no "this shell is still pointed at the emulator" ;;
  *)             ok "AWS account $ACCOUNT" ;;
esac

# 4. The state bucket has to exist first; Terraform cannot create its own.
BUCKET=$(grep -oE 'bedrock-tfstate-[a-z0-9-]+' terraform/backend.tf | head -1)
if [ -z "$BUCKET" ]; then
  no "backend.tf still has the <student-id> placeholder"
elif aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  ok "state bucket s3://$BUCKET exists"
else
  no "state bucket s3://$BUCKET does not exist - run scripts/bootstrap-state-bucket.sh"
fi

# 5. Variable values.
if [ -f terraform/terraform.tfvars ]; then
  grep -q 'example.com\|your-github-username\|123456789012' terraform/terraform.tfvars \
    && no "terraform.tfvars still has placeholder values in it" \
    || ok "terraform.tfvars filled in"
  grep -q 'cluster_admin_principal_arns' terraform/terraform.tfvars \
    && ok "cluster_admin_principal_arns is set" \
    || no "cluster_admin_principal_arns missing - you will not be able to run kubectl"
else
  no "terraform/terraform.tfvars does not exist (copy terraform.tfvars.example)"
fi

# 6. The reference app.
[ -d src ] && [ -d helm-chart ] \
  && ok "src/ and helm-chart/ are present" \
  || no "src/ and/or helm-chart/ missing - copy them from microservices-demo v0.10.7"

printf '\n  %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = "0" ] || { echo "  Fix the failures above before running terraform apply."; exit 1; }
echo "  Safe to run: terraform -chdir=terraform init"
