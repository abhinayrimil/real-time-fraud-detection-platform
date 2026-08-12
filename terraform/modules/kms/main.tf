# Single shared CMK for every S3 bucket + DynamoDB table in this project.
# One key, not one per module — each consuming module grants its own role
# kms:Decrypt/GenerateDataKey via IAM policy (least privilege lives there,
# not here).

data "aws_caller_identity" "current" {}

resource "aws_kms_key" "this" {
  description         = "${var.project} ${var.environment} shared encryption key"
  enable_key_rotation = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "EnableIAMUserPermissions"
      Effect    = "Allow"
      Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action    = "kms:*"
      Resource  = "*"
    }]
  })

  tags = var.tags
}

resource "aws_kms_alias" "this" {
  name          = "alias/${var.project}-${var.environment}"
  target_key_id = aws_kms_key.this.key_id
}
