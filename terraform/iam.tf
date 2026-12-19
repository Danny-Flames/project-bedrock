# ---------------------------------------------------------------------------
# IAM: the two EKS service roles, the Load Balancer Controller role, the
# read-only developer user, and the GitHub Actions OIDC provider and role.
# ---------------------------------------------------------------------------

# --- EKS cluster role ------------------------------------------------------

data "aws_iam_policy_document" "eks_cluster_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "cluster" {
  name               = "project-bedrock-cluster-role"
  assume_role_policy = data.aws_iam_policy_document.eks_cluster_assume.json
}

resource "aws_iam_role_policy_attachment" "cluster_eks_cluster_policy" {
  role       = aws_iam_role.cluster.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSClusterPolicy"
}

# --- EKS node role ---------------------------------------------------------

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "node" {
  name               = "project-bedrock-node-role"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

# The three policies EKS documents for a managed node group, and nothing else.
resource "aws_iam_role_policy_attachment" "node_worker" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKSWorkerNodePolicy"
}

resource "aws_iam_role_policy_attachment" "node_cni" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy"
}

# Lets the kubelet pull the 11 images out of ECR. Read-only: nodes pull, the
# pipeline pushes.
resource "aws_iam_role_policy_attachment" "node_ecr" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

# --- AWS Load Balancer Controller role (Pod Identity) ----------------------

# Pod Identity uses a different trust principal from IRSA. There is no OIDC
# provider and no audience condition here: the binding to a specific namespace
# and service account is expressed by the aws_eks_pod_identity_association in
# eks.tf, not by this trust policy. sts:TagSession is required - without it the
# Pod Identity Agent cannot attach the session tags that identify the pod and
# every AssumeRole fails.
data "aws_iam_policy_document" "pods_assume" {
  statement {
    effect = "Allow"

    actions = [
      "sts:AssumeRole",
      "sts:TagSession",
    ]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lbc" {
  name               = "bedrock-lbc"
  assume_role_policy = data.aws_iam_policy_document.pods_assume.json
}

# Vendored from the aws-load-balancer-controller repository at tag v3.7.1,
# which is the release matching Helm chart version 3.7.1 - the version
# scripts/install-lbc.sh installs. If you pin a different chart version, run
# scripts/refresh-lbc-policy.sh to replace this file with the matching one;
# a policy from a different release is the usual reason an Ingress never gets
# an address.
resource "aws_iam_role_policy" "lbc" {
  name   = "bedrock-lbc-policy"
  role   = aws_iam_role.lbc.id
  policy = file("${path.module}/policies/lbc-iam-policy.json")
}

# --- Read-only developer user ----------------------------------------------

resource "aws_iam_user" "dev_view" {
  name = "bedrock-dev-view"

  # So terraform destroy can remove the user even though the access key and
  # login profile were created by hand outside Terraform.
  force_destroy = true
}

# ReadOnlyAccess and nothing else - DEV-01 checks that this is the user's only
# attached policy, so do not add a second one, not even to "fix" something.
resource "aws_iam_user_policy_attachment" "dev_view_readonly" {
  user       = aws_iam_user.dev_view.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/ReadOnlyAccess"
}

# Deliberately NOT here:
#
#   aws_iam_access_key.dev_view       - the secret would land in state, and
#                                       state is readable by anyone who can
#                                       read the bucket. Created by hand with
#                                       scripts/create-dev-credentials.sh.
#   aws_iam_user_login_profile        - same reason; the generated password is
#                                       stored in state in plaintext.
#
# ReadOnlyAccess lets the developer read Secrets Manager METADATA
# (describe-secret) but not secret VALUES (get-secret-value), which is the
# distinction DEV-03 tests. That is a property of the managed policy, not
# something configured here.

# --- GitHub Actions OIDC ---------------------------------------------------

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_policy_document" "github_actions_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    # Without this, any GitHub repository in the world could assume the role.
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Scoped to this repository, any ref or context. The wildcard is needed
    # because the two workflows present different subjects: a pull_request job
    # is repo:<owner>/<repo>:pull_request, while a job using the production
    # environment is repo:<owner>/<repo>:environment:production. Pinning to one
    # of them breaks the other.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values = ["repo:${var.github_repo}:*",
        "repo:${split("/", var.github_repo)[0]}@*/${split("/", var.github_repo)[1]}@*:*",
      "repo:${split("/", var.github_repo)[0]}@*/${split("/", var.github_repo)[1]}@*:*"]
    }
  }
}

resource "aws_iam_role" "github_actions" {
  name               = "bedrock-github-actions"
  assume_role_policy = data.aws_iam_policy_document.github_actions_assume.json
}

# AdministratorAccess because the Terraform workflow applies the whole stack,
# including IAM. The brief allows it for this exam. In a real platform this
# would be a scoped policy, or Terraform would run against a separate account.
resource "aws_iam_role_policy_attachment" "github_actions_admin" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AdministratorAccess"
}
