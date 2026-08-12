data "aws_caller_identity" "current" {}

# --- DynamoDB feature store ---
# PK = ENTITY#{entity_type}#{entity_id} (e.g. ENTITY#USER#usr_99812),
# SK = feature-set name (e.g. AGG_REALTIME_V1) — per FINSEC-FRAUD-RT-01.
# billing_mode defaults on-demand (matches spiky, transaction-driven load
# without guessing capacity); flip to PROVISIONED for prod once real TPS
# numbers exist, which enables the autoscaling target/policy below.

resource "aws_dynamodb_table" "features" {
  name         = "${var.project}-${var.environment}-FraudFeatureStore"
  billing_mode = var.billing_mode
  hash_key     = "PK"
  range_key    = "SK"

  read_capacity  = var.billing_mode == "PROVISIONED" ? var.provisioned_read_capacity : null
  write_capacity = var.billing_mode == "PROVISIONED" ? var.provisioned_write_capacity : null

  attribute {
    name = "PK"
    type = "S"
  }

  attribute {
    name = "SK"
    type = "S"
  }

  ttl {
    attribute_name = "ttl"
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

# Provisioned + autoscaling override for predictable high-volume spikes —
# only created when billing_mode = "PROVISIONED".
resource "aws_appautoscaling_target" "read" {
  count              = var.billing_mode == "PROVISIONED" ? 1 : 0
  service_namespace  = "dynamodb"
  resource_id        = "table/${aws_dynamodb_table.features.name}"
  scalable_dimension = "dynamodb:table:ReadCapacityUnits"
  min_capacity       = var.provisioned_read_capacity
  max_capacity       = var.autoscaling_max_capacity
}

resource "aws_appautoscaling_policy" "read" {
  count              = var.billing_mode == "PROVISIONED" ? 1 : 0
  name               = "${var.project}-${var.environment}-features-read-scaling"
  service_namespace  = aws_appautoscaling_target.read[0].service_namespace
  resource_id        = aws_appautoscaling_target.read[0].resource_id
  scalable_dimension = aws_appautoscaling_target.read[0].scalable_dimension
  policy_type        = "TargetTrackingScaling"

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "DynamoDBReadCapacityUtilization"
    }
    target_value = 70.0
  }
}

resource "aws_appautoscaling_target" "write" {
  count              = var.billing_mode == "PROVISIONED" ? 1 : 0
  service_namespace  = "dynamodb"
  resource_id        = "table/${aws_dynamodb_table.features.name}"
  scalable_dimension = "dynamodb:table:WriteCapacityUnits"
  min_capacity       = var.provisioned_write_capacity
  max_capacity       = var.autoscaling_max_capacity
}

resource "aws_appautoscaling_policy" "write" {
  count              = var.billing_mode == "PROVISIONED" ? 1 : 0
  name               = "${var.project}-${var.environment}-features-write-scaling"
  service_namespace  = aws_appautoscaling_target.write[0].service_namespace
  resource_id        = aws_appautoscaling_target.write[0].resource_id
  scalable_dimension = aws_appautoscaling_target.write[0].scalable_dimension
  policy_type        = "TargetTrackingScaling"

  target_tracking_scaling_policy_configuration {
    predefined_metric_specification {
      predefined_metric_type = "DynamoDBWriteCapacityUtilization"
    }
    target_value = 70.0
  }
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
