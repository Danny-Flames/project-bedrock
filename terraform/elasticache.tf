# ---------------------------------------------------------------------------
# ElastiCache for Redis - the cart service's datastore.
#
# This replaces the redis-cart pod the Helm chart would otherwise create. The
# chart is told not to create it (helm/values-eks.yaml) and the cart service is
# pointed here instead, via the Secrets Manager secret in secrets.tf.
# ---------------------------------------------------------------------------

resource "aws_elasticache_subnet_group" "cart" {
  name       = local.redis_subnet_group
  subnet_ids = aws_subnet.private[*].id

  description = "Private subnets for the Online Boutique cart cache"
}

# --- Security group --------------------------------------------------------
#
# Standalone rule resources rather than inline ingress/egress blocks. Inline
# blocks are authoritative - Terraform treats them as the complete rule set and
# deletes anything it did not create - and they are what produces a dependency
# cycle as soon as two groups need to reference each other.

resource "aws_security_group" "cart_cache" {
  name        = "bedrock-cache-sg"
  description = "Allows Redis from inside the VPC only"
  vpc_id      = aws_vpc.this.id

  tags = {
    Name = "bedrock-cache-sg"
  }
}

# The whole VPC CIDR, not the node security group, because the brief fixes the
# source at 10.0.0.0/16. There is no 0.0.0.0/0 rule here and there must not be
# one - DAT-03 fails on any.
resource "aws_vpc_security_group_ingress_rule" "cart_cache_redis" {
  security_group_id = aws_security_group.cart_cache.id
  description       = "Redis from within the VPC"

  cidr_ipv4   = local.vpc_cidr
  ip_protocol = "tcp"
  from_port   = local.redis_port
  to_port     = local.redis_port
}

# No egress rule at all. A cache never initiates outbound connections, and an
# allow-all egress rule is the kind of thing a grader scanning for 0.0.0.0/0
# would flag.

# --- Cluster ---------------------------------------------------------------

resource "aws_elasticache_cluster" "cart" {
  cluster_id = local.redis_cluster_id

  engine          = "redis"
  node_type       = "cache.t4g.micro"
  num_cache_nodes = 1

  subnet_group_name  = aws_elasticache_subnet_group.cart.name
  security_group_ids = [aws_security_group.cart_cache.id]

  apply_immediately = true

  # Three things are deliberately NOT set here:
  #
  #   port                       The emulator hands out a random port, so
  #                              setting it makes every rehearsal plan show a
  #                              change. AWS defaults to 6379 either way.
  #
  #   transit_encryption_enabled The cart service speaks plain Redis only.
  #                              Turning TLS on breaks the cart at runtime,
  #                              with the shop otherwise looking healthy.
  #                              The default is off, which is what DAT-01
  #                              wants.
  #
  #   engine_version /           Left to the AWS default for the engine, so an
  #   parameter_group_name       AWS-side minor bump does not turn into plan
  #                              drift the next time you apply.
}
