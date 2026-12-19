# ---------------------------------------------------------------------------
# Provider configuration, including the AWS Emulator switch.
#
# One provider block serves both targets. When use_emulator is false every
# emulator-only argument evaluates to null, which Terraform treats as unset, so
# the provider behaves exactly as it would if none of this were here.
# ---------------------------------------------------------------------------

terraform {
  # use_lockfile in the S3 backend (backend.tf) is generally available from
  # 1.11, so that is the floor.
  required_version = ">= 1.11.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

provider "aws" {
  region = var.region

  # Applied to every resource that supports tags, which is what STD-04 checks.
  # Anything created outside Terraform (the state bucket) has to be tagged by
  # hand - scripts/bootstrap-state-bucket.sh does that.
  default_tags {
    tags = {
      Project = var.project_tag
    }
  }

  # --- Emulator wiring -----------------------------------------------------
  #
  # The emulator writes a fresh credentials file and a self-signed CA to
  # ~/.aws/emulator/9297/ every time it starts.
  #
  # pathexpand() is the default because it is right on Linux and macOS. On
  # Windows it is not reliable: terraform.exe is a native Win32 program, and
  # what "~" expands to depends on whether Git Bash handed it a POSIX HOME
  # (/c/Users/you) or Windows did (C:\Users\you). The first is meaningless to a
  # native program and produces "no such file or directory" on a file that is
  # plainly there.
  #
  # So the rehearsal script passes these in explicitly, already converted to the
  # native form. The pathexpand() fallback keeps the brief's own command
  # (terraform apply -var-file=emulator.tfvars) working unchanged elsewhere.
  custom_ca_bundle = var.use_emulator ? coalesce(
    var.emulator_ca_bundle,
    pathexpand("~/.aws/emulator/9297/ca.pem")
  ) : null

  shared_credentials_files = var.use_emulator ? [coalesce(
    var.emulator_credentials_file,
    pathexpand("~/.aws/emulator/9297/emulator_credentials")
  )] : null

  # The emulator issues credentials for account 000000000000 that would not
  # survive a real STS check, serves a region it does not need to validate, and
  # has no instance metadata service. All three checks have to be off.
  skip_credentials_validation = var.use_emulator
  skip_metadata_api_check     = var.use_emulator
  skip_region_validation      = var.use_emulator

  # Only the seven services this project actually calls are redirected. That is
  # deliberate: anything NOT in this list would be sent to real AWS during a
  # rehearsal. It is the reason there is no aws_cloudwatch_log_group in eks.tf -
  # EKS creates its own log group, and adding one here would mean adding an
  # eighth endpoint and an eighth thing that can go wrong.
  dynamic "endpoints" {
    for_each = var.use_emulator ? [1] : []

    content {
      ec2            = local.emulator_endpoint
      eks            = local.emulator_endpoint
      ecr            = local.emulator_endpoint
      elasticache    = local.emulator_endpoint
      iam            = local.emulator_endpoint
      secretsmanager = local.emulator_endpoint
      sts            = local.emulator_endpoint
    }
  }
}

data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}
