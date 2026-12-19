# ---------------------------------------------------------------------------
# Input variables.
#
# Almost every name in this project is fixed by the exam brief, so very little
# is variable. What IS variable is the handful of values that differ per
# student: the AWS identities that get cluster-admin, the GitHub repository the
# OIDC role trusts, and the address the budget alert goes to.
# ---------------------------------------------------------------------------

variable "use_emulator" {
  description = <<-EOT
    When true, point every AWS provider endpoint at the local AWS Emulator on
    https://127.0.0.1:9297 and skip the credential, region and metadata checks
    that only make sense against real AWS. Set by emulator.tfvars during the
    Stage 1 rehearsal; false everywhere else.
  EOT
  type        = bool
  default     = false
}

variable "emulator_ca_bundle" {
  description = <<-EOT
    Absolute path to the emulator's CA certificate, in the form the Terraform
    binary itself understands. Leave empty to fall back to
    pathexpand("~/.aws/emulator/9297/ca.pem"), which is correct on Linux and
    macOS. scripts/rehearse-on-emulator.sh fills it in on Windows, where a
    POSIX path would not open.
  EOT
  type        = string
  default     = ""
}

variable "emulator_credentials_file" {
  description = "Same as emulator_ca_bundle, for the credentials file."
  type        = string
  default     = ""
}

variable "region" {
  description = "AWS region. Fixed at us-east-1 by the brief."
  type        = string
  default     = "us-east-1"
}

variable "project_tag" {
  description = "Value of the Project tag applied to every resource via default_tags."
  type        = string
  default     = "barakat-2026-capstone"
}

variable "availability_zones" {
  description = "The two AZs the subnets are spread across. Fixed by the brief."
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b"]
}

variable "budget_notification_email" {
  description = "Address that receives the bedrock-budget alert at 80% of $20."
  type        = string
}

variable "github_repo" {
  description = <<-EOT
    owner/repo of the GitHub repository allowed to assume bedrock-github-actions.
    The OIDC trust policy is scoped to this and nothing else, so a fork or any
    other repository cannot assume the role.
  EOT
  type        = string
}

variable "cluster_admin_principal_arns" {
  description = <<-EOT
    IAM identities that get an EKS access entry with AmazonEKSClusterAdminPolicy.
    Put the identity you run terraform apply as in here, or you will not be able
    to run kubectl against the cluster you just created.

    This is a plain variable rather than something derived from
    aws_caller_identity on purpose: for_each keys must be known at plan time.
  EOT
  type        = list(string)
  default     = []
}

# ---------------------------------------------------------------------------
# Fixed names. These are locals rather than variables because the grader checks
# them literally - a different value is a failed check, not a configuration
# choice. They live here so there is one place to read them all.
# ---------------------------------------------------------------------------

locals {
  cluster_name    = "project-bedrock-cluster"
  cluster_version = "1.37"
  node_group_name = "bedrock-nodes"
  vpc_name        = "project-bedrock-vpc"
  vpc_cidr        = "10.0.0.0/16"

  redis_cluster_id   = "bedrock-cart-redis"
  redis_subnet_group = "bedrock-cache-subnets"
  redis_secret_name  = "project-bedrock/cart-redis"
  redis_port         = 6379

  ecr_namespace = "project-bedrock"

  # The 11 Online Boutique services. Each one gets an ECR repository named
  # project-bedrock/<service>, and the Helm chart builds its image reference as
  # images.repository/<service>:<tag> - so these names must match the chart's
  # service names exactly, not just the directory names under src/.
  services = [
    "adservice",
    "cartservice",
    "checkoutservice",
    "currencyservice",
    "emailservice",
    "frontend",
    "loadgenerator",
    "paymentservice",
    "productcatalogservice",
    "recommendationservice",
    "shippingservice",
  ]

  # Subnet layout. /20 gives 4091 usable addresses per subnet, which is far more
  # than three nodes need, but EKS assigns pod IPs from the subnet via the VPC
  # CNI so it is worth having the room.
  public_subnet_cidrs  = ["10.0.0.0/20", "10.0.16.0/20"]
  private_subnet_cidrs = ["10.0.128.0/20", "10.0.144.0/20"]

  emulator_endpoint = "https://127.0.0.1:9297"
}
