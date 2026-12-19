#!/usr/bin/env bash
# The manual version of what deploy.yml does. Use it for the first deploy, when
# the pipeline does not exist yet, and whenever you want to redeploy without a
# commit.
#
#   ./scripts/deploy-app.sh            # tag with the current commit SHA
#   ./scripts/deploy-app.sh <sha>      # tag with a specific SHA
set -euo pipefail

cd "$(dirname "$0")/.."

NAMESPACE="online-boutique"
RELEASE="onlineboutique"
SECRET_ID="project-bedrock/cart-redis"

PREFIX=$(terraform -chdir=terraform output -raw ecr_repository_prefix)
TAG="${1:-$(git rev-parse HEAD)}"

echo "==> prefix: $PREFIX"
echo "==> tag:    $TAG"

# Read the endpoint from Secrets Manager rather than typing it. This is also
# why the endpoint never appears in helm/values-eks.yaml (DAT-06).
REDIS=$(aws secretsmanager get-secret-value \
  --secret-id "$SECRET_ID" \
  --query SecretString --output text)

echo "==> redis:  ${REDIS%%.*}.*** (masked)"

helm upgrade --install "$RELEASE" ./helm-chart \
  -n "$NAMESPACE" --create-namespace \
  -f helm/values-eks.yaml \
  --set images.repository="$PREFIX" \
  --set images.tag="$TAG" \
  --set cartDatabase.connectionString="$REDIS" \
  --wait --timeout 10m

kubectl apply -f k8s/ingress.yaml

echo
echo "==> waiting for the ALB address (2-3 minutes is normal)"
for i in $(seq 1 60); do
  HOST=$(kubectl get ingress boutique-ingress -n "$NAMESPACE" \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  [ -n "$HOST" ] && break
  sleep 10
done

if [ -z "${HOST:-}" ]; then
  echo "No address after 10 minutes. Controller logs:"
  kubectl logs -n kube-system deploy/aws-load-balancer-controller --tail=50
  exit 1
fi

echo "==> ALB: $HOST"
echo "==> http://$HOST"
echo
echo "Put that in submission.json as store_url."
