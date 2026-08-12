data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# --- IAM: EMR service role + EC2 instance profile for the transient cluster ---
# Separate from streaming-emr's roles even though the pattern is identical —
# each cluster's blast radius stays independent (training compromise
# shouldn't imply streaming-cluster access, and vice versa).

resource "aws_iam_role" "emr_service" {
  name = "${var.project}-${var.environment}-emr-training-service"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "elasticmapreduce.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "emr_service" {
  role       = aws_iam_role.emr_service.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonElasticMapReduceRole"
}

resource "aws_iam_role" "emr_ec2" {
  name = "${var.project}-${var.environment}-emr-training-ec2"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy" "emr_ec2" {
  name = "${var.project}-${var.environment}-emr-training-ec2"
  role = aws_iam_role.emr_ec2.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadDataLake"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:ListBucket"]
        Resource = [
          var.raw_bucket_arn, "${var.raw_bucket_arn}/*",
          var.processed_bucket_arn, "${var.processed_bucket_arn}/*",
        ]
      },
      {
        Sid      = "WriteModel"
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject", "s3:ListBucket"]
        Resource = [var.model_bucket_arn, "${var.model_bucket_arn}/*"]
      },
      {
        Sid      = "UseKey"
        Effect   = "Allow"
        Action   = ["kms:Decrypt", "kms:GenerateDataKey"]
        Resource = var.kms_key_arn
      },
      {
        Sid      = "ClusterLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/emr/${var.project}-${var.environment}-training*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "emr_ec2" {
  name = "${var.project}-${var.environment}-emr-training-ec2"
  role = aws_iam_role.emr_ec2.name
}

resource "aws_emr_security_configuration" "this" {
  name = "${var.project}-${var.environment}-training"

  configuration = jsonencode({
    EncryptionConfiguration = {
      EnableInTransitEncryption = false
      EnableAtRestEncryption    = true
      AtRestEncryptionConfiguration = {
        S3EncryptionConfiguration = {
          EncryptionMode = "SSE-KMS"
          AwsKmsKey      = var.kms_key_arn
        }
        LocalDiskEncryptionConfiguration = {
          EncryptionKeyProviderType = "AwsKms"
          AwsKmsKey                 = var.kms_key_arn
        }
      }
    }
  })
}

resource "aws_cloudwatch_log_group" "emr" {
  name              = "/aws/emr/${var.project}-${var.environment}-training"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_s3_object" "training_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/training_job.py"
  source = "${path.module}/../../../spark/training_job.py"
  etag   = filemd5("${path.module}/../../../spark/training_job.py")
}

resource "aws_s3_object" "salting_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/salting.py"
  source = "${path.module}/../../../spark/salting.py"
  etag   = filemd5("${path.module}/../../../spark/salting.py")
}

resource "aws_s3_object" "train_model_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/train_model.py"
  source = "${path.module}/../../../spark/train_model.py"
  etag   = filemd5("${path.module}/../../../spark/train_model.py")
}

resource "aws_s3_object" "bootstrap_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/emr_bootstrap.sh"
  source = "${path.module}/../../../config/emr_bootstrap.sh"
  etag   = filemd5("${path.module}/../../../config/emr_bootstrap.sh")
}

# --- Trigger Lambda: EventBridge (nightly) -> RunJobFlow (transient cluster) ---

data "archive_file" "trigger" {
  type        = "zip"
  source_dir  = "${path.module}/../../../lambdas/training_trigger"
  output_path = "${path.module}/../../../.build/training_trigger.zip"
}

resource "aws_cloudwatch_log_group" "trigger" {
  name              = "/aws/lambda/${var.project}-${var.environment}-training-trigger"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

resource "aws_iam_role" "trigger" {
  name = "${var.project}-${var.environment}-training-trigger-lambda"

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

resource "aws_iam_role_policy" "trigger" {
  name = "${var.project}-${var.environment}-training-trigger-lambda"
  role = aws_iam_role.trigger.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Logs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.trigger.arn}:*"
      },
      {
        Sid      = "RunTrainingCluster"
        Effect   = "Allow"
        Action   = ["elasticmapreduce:RunJobFlow", "elasticmapreduce:AddTags"]
        Resource = "*"
      },
      {
        Sid      = "PassEmrRoles"
        Effect   = "Allow"
        Action   = "iam:PassRole"
        Resource = [aws_iam_role.emr_service.arn, aws_iam_role.emr_ec2.arn]
      }
    ]
  })
}

resource "aws_lambda_function" "trigger" {
  function_name    = "${var.project}-${var.environment}-training-trigger"
  role             = aws_iam_role.trigger.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 30
  memory_size      = 256
  filename         = data.archive_file.trigger.output_path
  source_code_hash = data.archive_file.trigger.output_base64sha256

  environment {
    variables = {
      RELEASE_LABEL          = var.release_label
      LOG_URI                = "s3://${var.raw_bucket_name}/emr-logs/training/"
      SUBNET_ID              = var.vpc_subnet_id
      SECURITY_GROUP_ID      = var.emr_security_group_id
      SERVICE_ROLE_ARN       = aws_iam_role.emr_service.arn
      INSTANCE_PROFILE_ARN   = aws_iam_instance_profile.emr_ec2.arn
      SECURITY_CONFIGURATION = aws_emr_security_configuration.this.name
      MASTER_INSTANCE_TYPE   = var.master_instance_type
      CORE_INSTANCE_TYPE     = var.core_instance_type
      CORE_INSTANCE_COUNT    = tostring(var.core_instance_count)
      TASK_INSTANCE_TYPE     = var.task_instance_type
      TASK_INSTANCE_COUNT    = tostring(var.task_instance_count)
      TASK_SPOT_BID_PRICE    = var.task_spot_bid_price
      SCRIPT_S3_PATH         = "s3://${var.raw_bucket_name}/${aws_s3_object.training_script.key}"
      SALTING_SCRIPT_S3_PATH = "s3://${var.raw_bucket_name}/${aws_s3_object.salting_script.key}"
      TRAIN_MODEL_S3_PATH    = "s3://${var.raw_bucket_name}/${aws_s3_object.train_model_script.key}"
      BOOTSTRAP_S3_PATH      = "s3://${var.raw_bucket_name}/${aws_s3_object.bootstrap_script.key}"
      RAW_BUCKET             = var.raw_bucket_name
      PROCESSED_BUCKET       = var.processed_bucket_name
      MODEL_BUCKET           = var.model_bucket_name
    }
  }

  depends_on = [aws_cloudwatch_log_group.trigger]
  tags       = var.tags
}

resource "aws_cloudwatch_event_rule" "nightly" {
  name                = "${var.project}-${var.environment}-training-nightly"
  schedule_expression = var.schedule_expression
  tags                = var.tags
}

resource "aws_cloudwatch_event_target" "trigger" {
  rule = aws_cloudwatch_event_rule.nightly.name
  arn  = aws_lambda_function.trigger.arn
}

resource "aws_lambda_permission" "allow_events" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.trigger.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.nightly.arn
}
