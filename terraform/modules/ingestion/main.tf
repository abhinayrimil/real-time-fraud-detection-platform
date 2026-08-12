data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# --- SQS: FIFO main queue + FIFO DLQ, both KMS-encrypted ---
# FIFO per FINSEC-FRAUD-RT-01: producer (payment gateway) supplies
# MessageDeduplicationId = $tx_id, so content-based dedup stays off here.
# MessageGroupId = user_id (set by the producer) keeps per-user ordering
# while fifo_throughput_limit=perMessageGroupId lets throughput scale
# across many groups well past the 10k TPS target.

resource "aws_sqs_queue" "dlq" {
  name              = "${var.project}-${var.environment}-ingest-dlq.fifo"
  fifo_queue        = true
  kms_master_key_id = var.kms_key_id
  tags              = var.tags
}

resource "aws_sqs_queue" "main" {
  name                        = "${var.project}-${var.environment}-ingest.fifo"
  fifo_queue                  = true
  content_based_deduplication = false
  deduplication_scope         = "messageGroup"
  fifo_throughput_limit       = "perMessageGroupId"
  kms_master_key_id           = var.kms_key_id
  visibility_timeout_seconds  = 30

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq.arn
    maxReceiveCount     = 3
  })

  tags = var.tags
}

# --- S3 raw zone ---

resource "aws_s3_bucket" "raw" {
  bucket = "${var.project}-${var.environment}-raw-${data.aws_caller_identity.current.account_id}"
  tags   = var.tags
}

resource "aws_s3_bucket_versioning" "raw" {
  bucket = aws_s3_bucket.raw.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "raw" {
  bucket = aws_s3_bucket.raw.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "raw" {
  bucket                  = aws_s3_bucket.raw.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "raw_tls_only" {
  bucket = aws_s3_bucket.raw.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.raw.arn, "${aws_s3_bucket.raw.arn}/*"]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "raw" {
  bucket = aws_s3_bucket.raw.id

  rule {
    id     = "raw-tiering"
    status = "Enabled"
    filter {}

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }

    transition {
      days          = 90
      storage_class = "GLACIER"
    }

    expiration {
      days = var.raw_retention_days
    }
  }
}

# --- SNS fanout topic ---

resource "aws_sns_topic" "transaction_ingested" {
  name              = "${var.project}-${var.environment}-fraud-tx-events-topic"
  kms_master_key_id = var.kms_key_id
  tags              = var.tags
}

# --- Ingest Lambda ---

data "archive_file" "ingest" {
  type        = "zip"
  source_dir  = "${path.module}/../../../lambdas/ingest"
  output_path = "${path.module}/../../../.build/ingest.zip"
}

resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/aws/lambda/${var.project}-${var.environment}-ingest"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_iam_role" "ingest" {
  name = "${var.project}-${var.environment}-ingest-lambda"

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

resource "aws_iam_role_policy" "ingest" {
  name = "${var.project}-${var.environment}-ingest-lambda"
  role = aws_iam_role.ingest.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.ingest.arn}:*"
      },
      {
        Sid      = "ConsumeQueue"
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.main.arn
      },
      {
        Sid      = "WriteRawZone"
        Effect   = "Allow"
        Action   = ["s3:PutObject"]
        Resource = "${aws_s3_bucket.raw.arn}/*"
      },
      {
        Sid      = "PublishIngested"
        Effect   = "Allow"
        Action   = ["sns:Publish"]
        Resource = aws_sns_topic.transaction_ingested.arn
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

resource "aws_lambda_function" "ingest" {
  function_name    = "${var.project}-${var.environment}-ingest"
  role             = aws_iam_role.ingest.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 30
  memory_size      = 256
  filename         = data.archive_file.ingest.output_path
  source_code_hash = data.archive_file.ingest.output_base64sha256

  environment {
    variables = {
      RAW_BUCKET    = aws_s3_bucket.raw.bucket
      SNS_TOPIC_ARN = aws_sns_topic.transaction_ingested.arn
    }
  }

  depends_on = [aws_cloudwatch_log_group.ingest]
  tags       = var.tags
}

resource "aws_lambda_event_source_mapping" "ingest" {
  event_source_arn                   = aws_sqs_queue.main.arn
  function_name                      = aws_lambda_function.ingest.arn
  batch_size                         = var.batch_size
  maximum_batching_window_in_seconds = var.max_batching_window_seconds
}
