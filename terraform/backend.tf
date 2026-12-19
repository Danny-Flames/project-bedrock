# ---------------------------------------------------------------------------
# Remote state.
#
# Backend blocks cannot use variables, interpolation or locals - they are read
# before Terraform evaluates anything else. So the bucket name is a literal, and
# it is the ONE place in this repository where the student ID is hard-coded.
#
#   >>> REPLACE alt-soe-bar-026-0196 BELOW WITH YOUR STUDENT ID, LOWERCASE. <<<
#
# The bucket itself is created by hand (scripts/bootstrap-state-bucket.sh)
# because Terraform cannot create the bucket that holds its own state.
#
# use_lockfile = true is S3-native state locking, which replaced the DynamoDB
# lock table. Terraform writes a .tflock object beside the state and relies on
# S3 conditional writes, so there is no second resource to create or pay for.
# ---------------------------------------------------------------------------

terraform {
  backend "s3" {
    bucket       = "bedrock-tfstate-alt-soe-bar-026-0196"
    key          = "project-bedrock/terraform.tfstate"
    region       = "us-east-1"
    encrypt      = true
    use_lockfile = true
  }
}
