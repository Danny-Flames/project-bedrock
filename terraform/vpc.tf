# ---------------------------------------------------------------------------
# Network.
#
# Two public subnets (ALB, NAT gateway) and two private subnets (EKS nodes,
# ElastiCache) across us-east-1a and us-east-1b. One NAT gateway, shared by both
# private subnets - the brief fixes this at exactly one, and it is also the
# single biggest hourly cost after the control plane.
#
# The kubernetes.io/role tags are not decoration. The AWS Load Balancer
# Controller discovers which subnets to put an ALB in by reading them, so a
# missing tag shows up much later as an Ingress that never gets an address.
# ---------------------------------------------------------------------------

resource "aws_vpc" "this" {
  cidr_block = local.vpc_cidr

  # EKS requires both. Without DNS hostnames the kubelet cannot resolve the
  # cluster endpoint and nodes never join.
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = local.vpc_name
  }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "project-bedrock-igw"
  }
}

# --- Subnets ---------------------------------------------------------------

resource "aws_subnet" "public" {
  count = length(local.public_subnet_cidrs)

  vpc_id                  = aws_vpc.this.id
  cidr_block              = local.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true

  tags = {
    Name = "project-bedrock-public-${var.availability_zones[count.index]}"

    # Tells the Load Balancer Controller this subnet may host an
    # internet-facing load balancer.
    "kubernetes.io/role/elb" = "1"

    # Not required by the brief, but it is what makes subnet discovery
    # unambiguous when an account has more than one cluster.
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
  }
}

resource "aws_subnet" "private" {
  count = length(local.private_subnet_cidrs)

  vpc_id            = aws_vpc.this.id
  cidr_block        = local.private_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name = "project-bedrock-private-${var.availability_zones[count.index]}"

    "kubernetes.io/role/internal-elb"             = "1"
    "kubernetes.io/cluster/${local.cluster_name}" = "shared"
  }
}

# --- NAT gateway -----------------------------------------------------------

resource "aws_eip" "nat" {
  domain = "vpc"

  tags = {
    Name = "project-bedrock-nat-eip"
  }

  depends_on = [aws_internet_gateway.this]
}

resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.public[0].id

  tags = {
    Name = "project-bedrock-nat"
  }

  depends_on = [aws_internet_gateway.this]
}

# --- Routing ---------------------------------------------------------------

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "project-bedrock-public-rt"
  }
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# One private route table shared by both AZs, because there is one NAT gateway.
# With a NAT gateway per AZ you would want a route table per AZ so that an AZ
# failure does not take the other AZ's egress with it - that is the trade the
# brief makes to keep the cost down.
resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id

  tags = {
    Name = "project-bedrock-private-rt"
  }
}

resource "aws_route" "private_default" {
  route_table_id         = aws_route_table.private.id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.this.id
}

resource "aws_route_table_association" "private" {
  count = length(aws_subnet.private)

  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = aws_route_table.private.id
}
