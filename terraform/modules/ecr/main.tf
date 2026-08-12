# ECR repo for the scoring Lambda's container image. Building and pushing
# the image itself is a deploy-time/CI step (see lambdas/scoring/Dockerfile
# and the README) — Terraform only owns the repository and its lifecycle
# policy, not the image contents.

resource "aws_ecr_repository" "scoring" {
  name                 = "${var.project}-${var.environment}-scoring"
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = var.kms_key_arn
  }

  tags = var.tags
}

resource "aws_ecr_lifecycle_policy" "scoring" {
  repository = aws_ecr_repository.scoring.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Expire untagged images after ${var.untagged_expire_days} days"
      selection = {
        tagStatus   = "untagged"
        countType   = "sinceImagePushed"
        countUnit   = "days"
        countNumber = var.untagged_expire_days
      }
      action = { type = "expire" }
    }]
  })
}
