data "aws_caller_identity" "current" {}

# --- DynamoDB feature store ---
# On-demand billing: matches spiky, transaction-driven load without
# guessing capacity. Revisit provisioned + autoscaling once real prod TPS
# numbers exist.

resource "aws_dynamodb_table" "features" {
  name         = "${var.project}-${var.environment}-features"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "entity_id"
  range_key    = "window"

  attribute {
    name = "entity_id"
    type = "S"
  }

  attribute {
    name = "window"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }

  server_side_encryption {
    enabled     = true
    kms_key_arn = var.kms_key_arn
  }

  tags = var.tags
}

# --- feature-updater Lambda, triggered by ingestion's SNS topic ---

data "archive_file" "feature_updater" {
  type        = "zip"
  source_dir  = "${path.module}/../../../lambdas/feature_updater"
  output_path = "${path.module}/../../../.build/feature_updater.zip"
}

resource "aws_cloudwatch_log_group" "feature_updater" {
  name              = "/aws/lambda/${var.project}-${var.environment}-feature-updater"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_iam_role" "feature_updater" {
  name = "${var.project}-${var.environment}-feature-updater-lambda"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy" "feature_updater" {
  name = "${var.project}-${var.environment}-feature-updater-lambda"
  role = aws_iam_role.feature_updater.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.feature_updater.arn}:*"
      },
      {
        Sid      = "ReadRawTransaction"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${var.raw_bucket_arn}/*"
      },
      {
        Sid      = "UpsertFeatures"
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:UpdateItem"]
        Resource = aws_dynamodb_table.features.arn
      },
      {
        Sid      = "UseKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = var.kms_key_arn
      }
    ]
  })
}

resource "aws_lambda_function" "feature_updater" {
  function_name    = "${var.project}-${var.environment}-feature-updater"
  role             = aws_iam_role.feature_updater.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 30
  memory_size      = 256
  filename         = data.archive_file.feature_updater.output_path
  source_code_hash = data.archive_file.feature_updater.output_base64sha256

  environment {
    variables = {
      FEATURES_TABLE = aws_dynamodb_table.features.name
      RAW_BUCKET     = var.raw_bucket_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.feature_updater]
  tags       = var.tags
}

resource "aws_sns_topic_subscription" "feature_updater" {
  topic_arn = var.sns_topic_arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.feature_updater.arn
}

resource "aws_lambda_permission" "allow_sns" {
  statement_id  = "AllowSNSInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.feature_updater.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = var.sns_topic_arn
}
