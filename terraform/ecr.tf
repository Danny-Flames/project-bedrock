# ---------------------------------------------------------------------------
# One ECR repository per Online Boutique service.
#
# The repository names have to be project-bedrock/<service> because the Helm
# chart renders every image as images.repository/<serviceName>:<tag>, and
# images.repository is set to the account's ECR prefix plus /project-bedrock.
# ---------------------------------------------------------------------------

resource "aws_ecr_repository" "services" {
  for_each = toset(local.services)

  name = "${local.ecr_namespace}/${each.value}"

  # MUTABLE is required by the brief. It also matters in practice here: every
  # deploy tags all 11 images with the same commit SHA, and a retag of an
  # unchanged service would be rejected by an IMMUTABLE repository.
  image_tag_mutability = "MUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  # Without this, destroy fails on any repository that has images in it.
  force_delete = true
}

# Keep the last 10 images per repository. Every pipeline run pushes 11 new
# images, so without a lifecycle policy storage grows by about 11 images per
# commit and never shrinks.
resource "aws_ecr_lifecycle_policy" "services" {
  for_each = aws_ecr_repository.services

  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep only the 10 most recent images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}
