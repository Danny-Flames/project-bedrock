#!/usr/bin/env bash
# Steps 1 to 3 of the teardown, in the order that works.
#
#   ./scripts/teardown.sh
#
# Run this at the end of every work session. Step 4 (deleting the developer's
# access key and the state bucket) is deliberately NOT here - do that by hand,
# once, after your grade is published.
#
# Why the order matters: the Load Balancer Controller creates the ALB and its
# security groups outside Terraform's knowledge. terraform destroy does not know
# they exist, cannot delete them, and then cannot delete the VPC they sit in -
# so the destroy hangs on the VPC with no obvious cause. Deleting the Ingress
# first makes the controller clean up its own work.
set -euo pipefail

cd "$(dirname "$0")/.."

info() { printf '\033[0;36m==>\033[0m %s\n' "$*"; }

info "1/3  Deleting the Ingress and waiting for the ALB to go"
kubectl delete -f k8s/ingress.yaml --ignore-not-found

for i in $(seq 1 30); do
  COUNT=$(aws elbv2 describe-load-balancers \
    --query "length(LoadBalancers[?VpcId=='$(terraform -chdir=terraform output -raw vpc_id 2>/dev/null)'])" \
    --output text 2>/dev/null || echo 0)
  [ "$COUNT" = "0" ] && { echo "    ALB gone"; break; }
  echo "    $COUNT load balancer(s) still present... ${i}/30"
  sleep 10
done

info "2/3  Uninstalling the Helm releases"
helm uninstall kps -n monitoring --ignore-not-found || true
helm uninstall onlineboutique -n online-boutique --ignore-not-found || true
helm uninstall aws-load-balancer-controller -n kube-system --ignore-not-found || true

info "3/3  terraform destroy (about 14 minutes)"
terraform -chdir=terraform destroy -auto-approve

echo
info "Verifying nothing is left billing"
./scripts/verify-teardown.sh
