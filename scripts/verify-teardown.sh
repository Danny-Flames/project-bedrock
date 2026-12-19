#!/usr/bin/env bash
# Checks that nothing expensive survived the destroy. Exit code is 0 only if
# every check is empty.
set -uo pipefail

RC=0
check() {
  local label="$1"; shift
  local out
  out=$("$@" 2>/dev/null || true)
  if [ -z "$out" ] || [ "$out" = "None" ]; then
    printf '\033[0;32m  clear\033[0m %s\n' "$label"
  else
    printf '\033[0;31m  LEFT \033[0m %s -> %s\n' "$label" "$out"
    RC=1
  fi
}

echo "Billing check:"
check "EKS clusters"      aws eks list-clusters --query 'clusters[]' --output text
check "EC2 instances"     aws ec2 describe-instances \
                            --filters Name=instance-state-name,Values=running,pending \
                            --query 'Reservations[].Instances[].InstanceId' --output text
check "NAT gateways"      aws ec2 describe-nat-gateways \
                            --filter Name=state,Values=available,pending \
                            --query 'NatGateways[].NatGatewayId' --output text
check "Load balancers"    aws elbv2 describe-load-balancers \
                            --query 'LoadBalancers[].LoadBalancerName' --output text
check "ElastiCache"       aws elasticache describe-cache-clusters \
                            --query 'CacheClusters[].CacheClusterId' --output text
check "Elastic IPs"       aws ec2 describe-addresses \
                            --query 'Addresses[].AllocationId' --output text
check "Project VPCs"      aws ec2 describe-vpcs \
                            --filters Name=tag:Name,Values=project-bedrock-vpc \
                            --query 'Vpcs[].VpcId' --output text

echo
echo "Expected to survive (do not delete until after grading):"
echo "  - the state bucket and its versions"
echo "  - CloudWatch log group /aws/eks/project-bedrock-cluster/cluster"
echo "    (EKS creates it, Terraform does not manage it; a few KB, effectively free)"
echo "  - ECR repositories are destroyed with force_delete, so images go with them"

exit $RC
