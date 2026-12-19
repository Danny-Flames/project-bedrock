#!/usr/bin/env bash
# Creates the console password and access key for bedrock-dev-view, by hand.
#
#   ./scripts/create-dev-credentials.sh
#
# Deliberately NOT in Terraform: aws_iam_access_key puts the secret in state,
# and aws_iam_user_login_profile puts the password there too. State lives in S3
# and is readable by anything that can read the bucket.
#
# The output goes to a local file that .gitignore excludes. Copy the values into
# your submission Google Doc and nowhere else.
set -euo pipefail

cd "$(dirname "$0")/.."

USER_NAME="bedrock-dev-view"
OUT="dev-credentials.json"
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)

command -v jq >/dev/null || { echo "jq is required"; exit 1; }

# One access key per user is the limit worth keeping to - delete the old one
# first if you are regenerating.
echo "==> creating an access key for $USER_NAME"
KEY=$(aws iam create-access-key --user-name "$USER_NAME")

echo "==> creating a console login profile"
PASSWORD="$(openssl rand -base64 18)Aa1!"
aws iam create-login-profile \
  --user-name "$USER_NAME" \
  --password "$PASSWORD" \
  --no-password-reset-required >/dev/null 2>&1 \
  || echo "    (login profile already exists - leaving it alone)"

jq -n \
  --arg url "https://${ACCOUNT}.signin.aws.amazon.com/console" \
  --arg user "$USER_NAME" \
  --arg pass "$PASSWORD" \
  --arg akid "$(echo "$KEY" | jq -r .AccessKey.AccessKeyId)" \
  --arg secret "$(echo "$KEY" | jq -r .AccessKey.SecretAccessKey)" \
  '{console_sign_in_url:$url, username:$user, password:$pass,
    access_key_id:$akid, secret_access_key:$secret}' > "$OUT"

chmod 600 "$OUT"

echo
echo "Written to $OUT (gitignored, mode 600)."
echo "Copy these into the submission document, then set up the CLI profile:"
echo
echo "    aws configure --profile dev"
echo "    aws eks update-kubeconfig --name project-bedrock-cluster \\"
echo "      --region us-east-1 --profile dev --alias bedrock-dev"
