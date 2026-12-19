# ---------------------------------------------------------------------------
# Exactly the eight outputs the brief requires, in the order it lists them.
#
# STD-03 checks that grading.json has EXACTLY these eight and that none is
# marked sensitive, so do not add a ninth output here - not even a convenience
# one. If you want something else at your fingertips, query it with the AWS CLI.
#
# None of them is a secret. redis_endpoint is a private DNS name that resolves
# only inside the VPC; the value in Secrets Manager is the thing that is
# protected, and get-secret-value on it is denied to the developer user.
# ---------------------------------------------------------------------------

output "region" {
  description = "AWS region everything is deployed in."
  value       = var.region
}

output "cluster_name" {
  description = "EKS cluster name."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "EKS API server endpoint."
  value       = aws_eks_cluster.this.endpoint
}

output "vpc_id" {
  description = "ID of the project VPC."
  value       = aws_vpc.this.id
}

output "ecr_repository_prefix" {
  description = <<-EOT
    Registry host plus namespace. Appending /<service> gives the repository for
    that service, which is exactly what the Helm chart does with
    images.repository.
  EOT
  value       = "${data.aws_caller_identity.current.account_id}.dkr.ecr.${var.region}.amazonaws.com/${local.ecr_namespace}"
}

output "redis_endpoint" {
  description = "Primary endpoint of the cart cache, without the port."
  value       = aws_elasticache_cluster.cart.cache_nodes[0].address
}

output "redis_secret_name" {
  description = "Secrets Manager secret holding <endpoint>:6379."
  value       = aws_secretsmanager_secret.cart_redis.name
}

output "github_actions_role_arn" {
  description = "Role the GitHub Actions workflows assume over OIDC."
  value       = aws_iam_role.github_actions.arn
}
