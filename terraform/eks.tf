# ---------------------------------------------------------------------------
# EKS cluster, add-ons, node group, access entries and the Pod Identity
# association for the Load Balancer Controller.
# ---------------------------------------------------------------------------

resource "aws_eks_cluster" "this" {
  name     = local.cluster_name
  version  = local.cluster_version
  role_arn = aws_iam_role.cluster.arn

  # STANDARD support bills the control plane at $0.10/hour. A version that has
  # dropped out of standard support into extended support bills at $0.60/hour -
  # six times the price for the same cluster. That is the whole reason the
  # brief pins 1.37.
  upgrade_policy {
    support_type = "STANDARD"
  }

  access_config {
    # API, not API_AND_CONFIG_MAP. Access entries are the only authorisation
    # path; the aws-auth ConfigMap is not used at all, which is what DEV-05
    # checks.
    authentication_mode = "API"

    # Left false on purpose. The creator's admin rights come from an explicit
    # aws_eks_access_entry below instead, so cluster access is declared in code
    # and visible in the plan rather than being an invisible side effect of
    # whoever happened to run apply.
    bootstrap_cluster_creator_admin_permissions = false
  }

  vpc_config {
    # The control plane gets ENIs in all four subnets. Nodes only ever live in
    # the private ones - that is set on the node group, not here.
    subnet_ids = concat(aws_subnet.public[*].id, aws_subnet.private[*].id)

    endpoint_public_access  = true
    endpoint_private_access = true
  }

  # INF-05 checks these three exactly. EKS creates the log group
  # /aws/eks/<cluster>/cluster itself; it is deliberately not declared in
  # Terraform (see the comment in providers.tf) and so it survives destroy -
  # scripts/verify-teardown.sh points it out at the end.
  enabled_cluster_log_types = ["api", "audit", "authenticator"]

  # The role has to carry its policy before the cluster is created, or the
  # control plane cannot create its ENIs.
  depends_on = [
    aws_iam_role_policy_attachment.cluster_eks_cluster_policy,
  ]
}

# --- Add-ons ---------------------------------------------------------------
#
# addon_version is deliberately unset so EKS installs the default version for
# cluster 1.37. Pinning a version here means every plan after an AWS-side
# default bump shows a change, and a wrong pin fails apply outright.

resource "aws_eks_addon" "vpc_cni" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "vpc-cni"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"
}

resource "aws_eks_addon" "kube_proxy" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "kube-proxy"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"
}

# CoreDNS is a Deployment, not a DaemonSet, so it has nowhere to run until the
# node group exists. Installing it first leaves it Degraded.
resource "aws_eks_addon" "coredns" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "coredns"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [aws_eks_node_group.bedrock]
}

# The agent that hands Pod Identity credentials to pods. Without it the Load
# Balancer Controller's service account resolves to no credentials at all and
# the controller logs AccessDenied on every call.
resource "aws_eks_addon" "pod_identity_agent" {
  cluster_name = aws_eks_cluster.this.name
  addon_name   = "eks-pod-identity-agent"

  resolve_conflicts_on_create = "OVERWRITE"
  resolve_conflicts_on_update = "PRESERVE"

  depends_on = [aws_eks_node_group.bedrock]
}

# --- Node group ------------------------------------------------------------

resource "aws_eks_node_group" "bedrock" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = local.node_group_name
  node_role_arn   = aws_iam_role.node.arn
  subnet_ids      = aws_subnet.private[*].id

  instance_types = ["t3.medium"]
  ami_type       = "AL2023_x86_64_STANDARD"
  capacity_type  = "ON_DEMAND"
  disk_size      = 20

  scaling_config {
    min_size     = 2
    desired_size = 3
    max_size     = 3
  }

  update_config {
    max_unavailable = 1
  }

  # This is the dependency Terraform cannot see, and it is the one that costs
  # you twenty minutes when it is missing.
  #
  # subnet_ids creates a dependency on the SUBNETS. It creates no dependency on
  # the NAT gateway or on the route that points at it. A node in a private
  # subnet with no default route cannot reach the EKS API to register, cannot
  # pull the CNI image, and cannot talk to ECR - so the node group sits there
  # and fails after a ~20 minute timeout while the control plane bills the
  # whole time.
  depends_on = [
    aws_route.private_default,
    aws_route_table_association.private,
    aws_iam_role_policy_attachment.node_worker,
    aws_iam_role_policy_attachment.node_cni,
    aws_iam_role_policy_attachment.node_ecr,
  ]
}

# --- Cluster access --------------------------------------------------------
#
# for_each over a plain variable, not over anything computed. for_each keys must
# be known at plan time, and an ARN that comes back from another resource is
# not.

resource "aws_eks_access_entry" "admins" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "admins" {
  for_each = toset(var.cluster_admin_principal_arns)

  cluster_name  = aws_eks_cluster.this.name
  principal_arn = each.value
  policy_arn    = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.admins]
}

# The GitHub Actions role needs cluster-admin so deploy.yml can run Helm.
resource "aws_eks_access_entry" "github_actions" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.github_actions.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "github_actions" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_role.github_actions.arn
  policy_arn    = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.github_actions]
}

# The developer gets view, cluster-wide. AmazonEKSViewPolicy maps to the
# built-in `view` ClusterRole, which can list pods but cannot read Secrets and
# cannot create anything - exactly what DEV-04 tests.
resource "aws_eks_access_entry" "dev_view" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_user.dev_view.arn
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "dev_view" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_iam_user.dev_view.arn
  policy_arn    = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.dev_view]
}

# --- Pod Identity for the Load Balancer Controller -------------------------
#
# This is what replaces an IRSA annotation on the service account. The
# association binds (cluster, namespace, service account) to a role, so the
# Helm chart creates a plain service account with no AWS annotation at all -
# which is what APP-02 checks for.
resource "aws_eks_pod_identity_association" "lbc" {
  cluster_name    = aws_eks_cluster.this.name
  namespace       = "kube-system"
  service_account = "aws-load-balancer-controller"
  role_arn        = aws_iam_role.lbc.arn
}
