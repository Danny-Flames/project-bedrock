# ---------------------------------------------------------------------------
# The cart service's Redis connection string, in Secrets Manager.
#
# Terraform writes it from the cluster's own endpoint, so the value is never
# typed by hand and never appears in the repository. The deploy step reads it
# back at deploy time and passes it to Helm with --set, which is why
# helm/values-eks.yaml has no endpoint in it.
# ---------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "cart_redis" {
  name = local.redis_secret_name

  description = "host:port for the Online Boutique cart cache"

  # This matters more than it looks.
  #
  # The default is a 30-day recovery window: destroy only SCHEDULES the secret
  # for deletion, and the name stays reserved for those 30 days. Since this
  # stack is destroyed and rebuilt at the end of every work session, the next
  # terraform apply would fail with "a secret with this name is already
  # scheduled for deletion" - on day two, with no obvious cause.
  #
  # 0 deletes it immediately and makes the name reusable straight away.
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "cart_redis" {
  secret_id = aws_secretsmanager_secret.cart_redis.id

  # A plain string, not JSON. The cart service reads REDIS_ADDR as host:port,
  # and the chart passes cartDatabase.connectionString through verbatim - so
  # whatever is stored here is exactly what ends up in the deployment's
  # environment, which is what DAT-05 compares against redis_endpoint.
  secret_string = "${aws_elasticache_cluster.cart.cache_nodes[0].address}:${local.redis_port}"
}
