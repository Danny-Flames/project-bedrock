#!/usr/bin/env bash
# Installs the AWS Load Balancer Controller into kube-system.
#
#   ./scripts/install-lbc.sh
#
# Credentials come from the EKS Pod Identity association that Terraform created,
# so the service account gets NO IAM annotation. APP-02 checks for exactly that.
set -euo pipefail

cd "$(dirname "$0")/.."

CLUSTER="project-bedrock-cluster"
REGION="us-east-1"

# Pinned. The IAM policy vendored at terraform/policies/lbc-iam-policy.json came
# from the controller release matching this chart version; a mismatch between
# the two is the most common reason an Ingress never gets an address.
CHART_VERSION="3.7.1"

VPC_ID=$(terraform -chdir=terraform output -raw vpc_id)

helm repo add eks https://aws.github.io/eks-charts >/dev/null 2>&1 || true
helm repo update eks >/dev/null

helm upgrade --install aws-load-balancer-controller \
  eks/aws-load-balancer-controller \
  --version "$CHART_VERSION" \
  -n kube-system \
  --set clusterName="$CLUSTER" \
  --set region="$REGION" \
  --set vpcId="$VPC_ID" \
  --set serviceAccount.create=true \
  --set serviceAccount.name=aws-load-balancer-controller \
  --wait --timeout 5m

echo
kubectl -n kube-system rollout status deploy/aws-load-balancer-controller --timeout=300s

echo
echo "The service account must have NO eks.amazonaws.com/role-arn annotation:"
kubectl -n kube-system get sa aws-load-balancer-controller -o jsonpath='{.metadata.annotations}'
echo
