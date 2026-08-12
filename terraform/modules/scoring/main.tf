data "aws_caller_identity" "current" {}

# --- S3 model bucket (MLeap bundles written by training-emr) ---

resource "aws_s3_bucket" "model" {
  bucket = "${var.project}-${var.environment}-model-${data.aws_caller_identity.current.account_id}"
  tags   = var.tags
}

resource "aws_s3_bucket_versioning" "model" {
  bucket = aws_s3_bucket.model.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "model" {
  bucket = aws_s3_bucket.model.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "model" {
  bucket                  = aws_s3_bucket.model.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "model_tls_only" {
  bucket = aws_s3_bucket.model.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.model.arn, "${aws_s3_bucket.model.arn}/*"]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })
}

# --- Scoring Lambda: container image (xgboost/numpy need pre-compiled
# native extensions that don't fit a zip-deployed layer at this size) ---
# Image build/push is a deploy-time/CI step, not run by Terraform — see
# lambdas/scoring/Dockerfile and the README. image_tag is a tfvar so CI
# can publish a new image independently of terraform apply.

resource "aws_cloudwatch_log_group" "scoring" {
  name              = "/aws/lambda/${var.project}-${var.environment}-scoring"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_iam_role" "scoring" {
  name = "${var.project}-${var.environment}-scoring-lambda"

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

resource "aws_iam_role_policy" "scoring" {
  name = "${var.project}-${var.environment}-scoring-lambda"
  role = aws_iam_role.scoring.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.scoring.arn}:*"
      },
      {
        Sid      = "ReadFeatures"
        Effect   = "Allow"
        Action   = ["dynamodb:GetItem", "dynamodb:BatchGetItem"]
        Resource = var.features_table_arn
      },
      {
        Sid      = "ReadModel"
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "${aws_s3_bucket.model.arn}/*"
      },
      {
        Sid      = "UseKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = var.kms_key_arn
      }
    ]
  })
}

resource "aws_lambda_function" "scoring" {
  function_name = "${var.project}-${var.environment}-scoring"
  role          = aws_iam_role.scoring.arn
  package_type  = "Image"
  image_uri     = "${var.ecr_repository_url}:${var.image_tag}"
  timeout       = 5
  # 2048MB gives ~1.2 vCPU for parallelized DynamoDB batch-gets + XGBoost
  # inference within the sub-100ms budget.
  memory_size = 2048
  publish     = true

  environment {
    variables = {
      FEATURES_TABLE = var.features_table_name
      MODEL_BUCKET   = aws_s3_bucket.model.bucket
      MODEL_KEY      = "v2/xgb_fraud_model.bin"
    }
  }

  depends_on = [aws_cloudwatch_log_group.scoring]
  tags       = var.tags
}

resource "aws_lambda_alias" "live" {
  name             = "live"
  function_name    = aws_lambda_function.scoring.function_name
  function_version = aws_lambda_function.scoring.version
}

# --- Provisioned concurrency on a schedule (peak transaction hours only) ---
# Flat 24/7 provisioned concurrency bills even when idle; scoping it to a
# schedule is the cheaper way to avoid cold starts on the sub-second path.

resource "aws_appautoscaling_target" "scoring" {
  count              = var.enable_provisioned_concurrency ? 1 : 0
  service_namespace  = "lambda"
  resource_id        = "function:${aws_lambda_function.scoring.function_name}:${aws_lambda_alias.live.name}"
  scalable_dimension = "lambda:function:ProvisionedConcurrency"
  min_capacity       = 0
  max_capacity       = var.peak_provisioned_concurrency
}

resource "aws_appautoscaling_scheduled_action" "scale_up" {
  count              = var.enable_provisioned_concurrency ? 1 : 0
  name               = "${var.project}-${var.environment}-scoring-peak-up"
  service_namespace  = aws_appautoscaling_target.scoring[0].service_namespace
  resource_id        = aws_appautoscaling_target.scoring[0].resource_id
  scalable_dimension = aws_appautoscaling_target.scoring[0].scalable_dimension
  schedule           = var.peak_start_cron

  scalable_target_action {
    min_capacity = var.peak_provisioned_concurrency
    max_capacity = var.peak_provisioned_concurrency
  }
}

resource "aws_appautoscaling_scheduled_action" "scale_down" {
  count              = var.enable_provisioned_concurrency ? 1 : 0
  name               = "${var.project}-${var.environment}-scoring-peak-down"
  service_namespace  = aws_appautoscaling_target.scoring[0].service_namespace
  resource_id        = aws_appautoscaling_target.scoring[0].resource_id
  scalable_dimension = aws_appautoscaling_target.scoring[0].scalable_dimension
  schedule           = var.peak_end_cron

  scalable_target_action {
    min_capacity = 0
    max_capacity = 0
  }
}

# --- API Gateway HTTP API, IAM-authed, in front of the scoring Lambda ---

resource "aws_apigatewayv2_api" "scoring" {
  name          = "${var.project}-${var.environment}-scoring"
  protocol_type = "HTTP"
  tags          = var.tags
}

resource "aws_apigatewayv2_integration" "scoring" {
  api_id                 = aws_apigatewayv2_api.scoring.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_alias.live.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "score" {
  api_id             = aws_apigatewayv2_api.scoring.id
  route_key          = "POST /score"
  target             = "integrations/${aws_apigatewayv2_integration.scoring.id}"
  authorization_type = "AWS_IAM"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.scoring.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_burst_limit = var.throttle_burst_limit
    throttling_rate_limit  = var.throttle_rate_limit
  }

  tags = var.tags
}

resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_alias.live.function_name
  qualifier     = aws_lambda_alias.live.name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.scoring.execution_arn}/*/*"
}
