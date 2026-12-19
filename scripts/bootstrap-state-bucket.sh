#!/usr/bin/env bash
# Creates the one resource Terraform cannot create: the bucket that holds its
# own state. Run once, before the first terraform init.
#
#   ./scripts/bootstrap-state-bucket.sh bar25017
#
# Safe to re-run: every step is a no-op if it has already been done.
set -euo pipefail

STUDENT_ID="${1:?usage: $0 <student-id>   e.g. bar25017}"
BUCKET="bedrock-tfstate-${STUDENT_ID}"
REGION="us-east-1"

info() { printf '\033[0;36m==>\033[0m %s\n' "$*"; }
ok()   { printf '\033[0;32m  ok\033[0m %s\n' "$*"; }

info "Account: $(aws sts get-caller-identity --query Account --output text)"
info "Bucket:  s3://${BUCKET}"

# us-east-1 is the one region where create-bucket must NOT be given a
# LocationConstraint. Passing one there fails with InvalidLocationConstraint.
if aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null; then
  ok "bucket already exists"
else
  aws s3api create-bucket --bucket "$BUCKET" --region "$REGION"
  ok "created"
fi

# Versioning is the undo button for a bad apply or a botched state operation.
aws s3api put-bucket-versioning \
  --bucket "$BUCKET" \
  --versioning-configuration Status=Enabled
ok "versioning enabled"

# State holds generated passwords, keys and endpoints in plaintext. It must
# never be world-readable.
aws s3api put-public-access-block \
  --bucket "$BUCKET" \
  --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
ok "public access blocked"

aws s3api put-bucket-encryption \
  --bucket "$BUCKET" \
  --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
ok "default encryption on"

# default_tags in the provider cannot reach this bucket, so tag it by hand -
# STD-04 and the budget's cost filter both go by this tag.
aws s3api put-bucket-tagging \
  --bucket "$BUCKET" \
  --tagging 'TagSet=[{Key=Project,Value=barakat-2026-capstone}]'
ok "tagged Project=barakat-2026-capstone"

echo
echo "Now put this bucket name in terraform/backend.tf:"
echo "    bucket = \"${BUCKET}\""
