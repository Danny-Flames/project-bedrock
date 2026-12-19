#!/usr/bin/env bash
# The 9.7 Developer access checks, run the way the grader runs them: as
# bedrock-dev-view, not as you.
#
# Set the profile up first:
#
#   aws configure --profile dev            # the key from create-dev-credentials.sh
#   aws eks update-kubeconfig --name project-bedrock-cluster \
#     --region us-east-1 --profile dev --alias bedrock-dev
#
#   ./scripts/check-dev-access.sh
set -uo pipefail

PROFILE="${1:-dev}"
CTX="${2:-bedrock-dev}"
PASS=0; FAIL=0
ok() { printf '\033[0;32m  PASS\033[0m %-8s %s\n' "$1" "$2"; PASS=$((PASS+1)); }
no() { printf '\033[0;31m  FAIL\033[0m %-8s %s\n' "$1" "$2"; FAIL=$((FAIL+1)); }

cd "$(dirname "$0")/.."

ARN=$(aws sts get-caller-identity --profile "$PROFILE" --query Arn --output text 2>/dev/null)
case "$ARN" in
  *":user/bedrock-dev-view") ok DEV-01a "identity is $ARN" ;;
  *) no DEV-01a "identity is '$ARN', expected .../user/bedrock-dev-view"; ;;
esac

# Run as YOU, not as the developer - a read-only user cannot list its own
# attached policies.
POLICIES=$(aws iam list-attached-user-policies --user-name bedrock-dev-view \
  --query 'AttachedPolicies[].PolicyName' --output text 2>/dev/null)
INLINE=$(aws iam list-user-policies --user-name bedrock-dev-view \
  --query 'PolicyNames' --output text 2>/dev/null)
[ "$POLICIES" = "ReadOnlyAccess" ] && [ -z "$INLINE" ] \
  && ok DEV-01b "ReadOnlyAccess is the only policy" \
  || no DEV-01b "attached='$POLICIES' inline='$INLINE'"

aws iam get-login-profile --user-name bedrock-dev-view >/dev/null 2>&1 \
  && ok DEV-02 "console login profile exists" \
  || no DEV-02 "no login profile - run scripts/create-dev-credentials.sh"

# describe must work, get must not. That is the whole point of the check.
aws secretsmanager describe-secret --secret-id project-bedrock/cart-redis \
  --profile "$PROFILE" >/dev/null 2>&1 \
  && ok DEV-03a "describe-secret works" \
  || no DEV-03a "describe-secret was denied - ReadOnlyAccess should allow it"

if aws secretsmanager get-secret-value --secret-id project-bedrock/cart-redis \
     --profile "$PROFILE" >/dev/null 2>&1; then
  no DEV-03b "get-secret-value SUCCEEDED - the developer can read the secret value"
else
  ok DEV-03b "get-secret-value is denied"
fi

kubectl --context "$CTX" get pods -A >/dev/null 2>&1 \
  && ok DEV-04a "can list pods in all namespaces" \
  || no DEV-04a "cannot list pods - check the access entry and the kubeconfig context"

for verb_res in "create deployments" "delete pods" "get secrets"; do
  set -- $verb_res
  ANS=$(kubectl --context "$CTX" auth can-i "$1" "$2" -n online-boutique 2>/dev/null)
  [ "$ANS" = "no" ] && ok "DEV-04" "can-i $1 $2 -> no" \
                    || no "DEV-04" "can-i $1 $2 -> '$ANS' (must be no)"
done

ENTRY=$(aws eks list-associated-access-policies --cluster-name project-bedrock-cluster \
  --principal-arn "$(aws iam get-user --user-name bedrock-dev-view --query User.Arn --output text 2>/dev/null)" \
  --query 'associatedAccessPolicies[].policyArn' --output text 2>/dev/null)
case "$ENTRY" in
  *AmazonEKSViewPolicy) ok DEV-05a "access entry has AmazonEKSViewPolicy" ;;
  *) no DEV-05a "associated policies: '$ENTRY'" ;;
esac

if kubectl get configmap aws-auth -n kube-system >/dev/null 2>&1; then
  kubectl get configmap aws-auth -n kube-system -o yaml | grep -q bedrock-dev-view \
    && no DEV-05b "the aws-auth ConfigMap mentions bedrock-dev-view" \
    || ok DEV-05b "aws-auth exists but does not mention the user"
else
  ok DEV-05b "there is no aws-auth ConfigMap at all (authentication_mode = API)"
fi

# The whole history, not just the working tree. A key deleted in a later commit
# is still in the history and still scores zero.
if git rev-list --all >/dev/null 2>&1; then
  HITS=$(git grep -IE '(AKIA|ASIA)[0-9A-Z]{16}' $(git rev-list --all) 2>/dev/null | head -5)
  [ -z "$HITS" ] && ok DEV-06 "no AWS access key in any commit" \
                 || no DEV-06 "key-shaped string found: $(echo "$HITS" | head -1)"
else
  no DEV-06 "not a git repository"
fi

printf '\n  passed %s   failed %s\n' "$PASS" "$FAIL"
[ "$FAIL" = "0" ]
