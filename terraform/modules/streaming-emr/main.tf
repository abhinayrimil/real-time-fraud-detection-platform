data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# --- S3 processed zone (windowed features in Parquet, training data) ---

resource "aws_s3_bucket" "processed" {
  bucket = "${var.project}-${var.environment}-processed-${data.aws_caller_identity.current.account_id}"
  tags   = var.tags
}

resource "aws_s3_bucket_versioning" "processed" {
  bucket = aws_s3_bucket.processed.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "processed" {
  bucket = aws_s3_bucket.processed.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "processed" {
  bucket                  = aws_s3_bucket.processed.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "processed_tls_only" {
  bucket = aws_s3_bucket.processed.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.processed.arn, "${aws_s3_bucket.processed.arn}/*"]
      Condition = {
        Bool = { "aws:SecureTransport" = "false" }
      }
    }]
  })
}

resource "aws_s3_bucket_lifecycle_configuration" "processed" {
  bucket = aws_s3_bucket.processed.id

  rule {
    id     = "processed-tiering"
    status = "Enabled"
    filter {}

    transition {
      days          = 60
      storage_class = "INTELLIGENT_TIERING"
    }
  }
}

# --- IAM: EMR service role (control plane) ---

resource "aws_iam_role" "emr_service" {
  name = "${var.project}-${var.environment}-emr-streaming-service"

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

# Instance-group autoscaling (task 2-20 nodes) needs its own role, trusted
# by both EMR and Application Auto Scaling.
resource "aws_iam_role" "emr_autoscaling" {
  name = "${var.project}-${var.environment}-emr-streaming-autoscaling"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Service = ["elasticmapreduce.amazonaws.com", "application-autoscaling.amazonaws.com"]
      }
      Action = "sts:AssumeRole"
    }]
  })

  tags = var.tags
}

resource "aws_iam_role_policy_attachment" "emr_autoscaling" {
  role       = aws_iam_role.emr_autoscaling.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonElasticMapReduceforAutoScalingRole"
}

# --- IAM: EC2 instance profile role (data plane) ---
# Deliberately NOT the AWS-managed AmazonElasticMapReduceforEC2Role — that
# policy grants broad account-wide S3 access. Scoped instead to exactly the
# buckets/table this cluster touches.

resource "aws_iam_role" "emr_ec2" {
  name = "${var.project}-${var.environment}-emr-streaming-ec2"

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
  name = "${var.project}-${var.environment}-emr-streaming-ec2"
  role = aws_iam_role.emr_ec2.id

  # ponytail: scoped to the buckets/table this job touches, not a general
  # "EMR needs broad AWS access" grant. If a future job needs another
  # resource, extend this policy explicitly rather than widening it.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "RawAndProcessedData"
        Effect = "Allow"
        Action = ["s3:GetObject", "s3:PutObject", "s3:ListBucket"]
        Resource = [
          var.raw_bucket_arn, "${var.raw_bucket_arn}/*",
          aws_s3_bucket.processed.arn, "${aws_s3_bucket.processed.arn}/*",
        ]
      },
      {
        Sid      = "FeatureStoreWrite"
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem", "dynamodb:UpdateItem", "dynamodb:GetItem"]
        Resource = var.features_table_arn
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
        Resource = "arn:aws:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:/aws/emr/${var.project}-${var.environment}-streaming*"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "emr_ec2" {
  name = "${var.project}-${var.environment}-emr-streaming-ec2"
  role = aws_iam_role.emr_ec2.name
}

resource "aws_cloudwatch_log_group" "emr" {
  name              = "/aws/emr/${var.project}-${var.environment}-streaming"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# --- Security configuration: at-rest encryption ---
# ponytail: in-transit (node-to-node TLS) needs a PEM certificate bundle
# uploaded to S3 (ACM Private CA or a self-managed CA) — out of scope for
# a Terraform-only skeleton. Add InTransitEncryptionConfiguration here once
# a cert bundle exists.

resource "aws_emr_security_configuration" "this" {
  name = "${var.project}-${var.environment}-streaming"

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

# --- Submit the streaming job as a step (script uploaded first so the
# cluster resource below can reference its S3 key) ---

resource "aws_s3_object" "streaming_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/streaming_feature_job.py"
  source = "${path.module}/../../../spark/streaming_feature_job.py"
  etag   = filemd5("${path.module}/../../../spark/streaming_feature_job.py")
}

resource "aws_s3_object" "bootstrap_script" {
  bucket = var.raw_bucket_name
  key    = "scripts/emr_bootstrap.sh"
  source = "${path.module}/../../../config/emr_bootstrap.sh"
  etag   = filemd5("${path.module}/../../../config/emr_bootstrap.sh")
}

# --- Long-running, autoscaling EMR cluster ---
# configurations_json mirrors config/spark_defaults.conf — keep both in
# sync by hand when either changes (see that file's header comment).

resource "aws_emr_cluster" "streaming" {
  name                              = "${var.project}-${var.environment}-streaming"
  release_label                     = var.release_label
  applications                      = ["Spark"]
  service_role                      = aws_iam_role.emr_service.arn
  security_configuration            = aws_emr_security_configuration.this.name
  log_uri                           = "s3://${var.raw_bucket_name}/emr-logs/streaming/"
  termination_protection            = true
  keep_job_flow_alive_when_no_steps = true
  autoscaling_role                  = aws_iam_role.emr_autoscaling.arn

  configurations_json = jsonencode([
    {
      Classification = "spark-defaults"
      Properties = {
        "spark.sql.shuffle.partitions"         = "200"
        "spark.sql.adaptive.enabled"           = "true"
        "spark.sql.adaptive.skewJoin.enabled"  = "true"
        "spark.streaming.backpressure.enabled" = "true"
        "spark.executor.extraJavaOptions"      = "-XX:+UseG1GC -XX:InitiatingHeapOccupancyPercent=35"
      }
    }
  ])

  bootstrap_action {
    name = "install-python-deps"
    path = "s3://${var.raw_bucket_name}/${aws_s3_object.bootstrap_script.key}"
  }

  ec2_attributes {
    subnet_id                         = var.vpc_subnet_id
    instance_profile                  = aws_iam_instance_profile.emr_ec2.arn
    additional_master_security_groups = var.emr_security_group_id
    additional_slave_security_groups  = var.emr_security_group_id
  }

  master_instance_group {
    instance_type  = var.master_instance_type
    instance_count = var.enable_multi_master ? 3 : 1
  }

  core_instance_group {
    instance_type  = var.core_instance_type
    instance_count = var.core_instance_count
  }

  step {
    name              = "streaming-feature-job"
    action_on_failure = "CONTINUE"

    hadoop_jar_step {
      jar = "command-runner.jar"
      args = [
        "spark-submit",
        "--deploy-mode", "cluster",
        "s3://${var.raw_bucket_name}/${aws_s3_object.streaming_script.key}",
        "--raw-bucket", var.raw_bucket_name,
        "--processed-bucket", aws_s3_bucket.processed.bucket,
        "--features-table", var.features_table_name,
      ]
    }
  }

  tags = var.tags
}

# Task (spot) instance group — separate resource so it can scale
# independently of core without forcing cluster replacement. Autoscaling
# policy matches FINSEC-FRAUD-RT-01: 2-20 nodes, scale on YARN memory
# pressure (the standard EMR autoscaling signal for a busy Spark cluster).
resource "aws_emr_instance_group" "task" {
  cluster_id     = aws_emr_cluster.streaming.id
  name           = "task"
  instance_type  = var.task_instance_type
  instance_count = var.task_instance_count
  bid_price      = var.task_spot_bid_price != "" ? var.task_spot_bid_price : null

  autoscaling_policy = jsonencode({
    Constraints = {
      MinCapacity = var.task_min_capacity
      MaxCapacity = var.task_max_capacity
    }
    Rules = [
      {
        Name        = "ScaleOutOnLowYARNMemory"
        Description = "Add nodes when available YARN memory drops below 15%"
        Action = {
          SimpleScalingPolicyConfiguration = {
            AdjustmentType    = "CHANGE_IN_CAPACITY"
            ScalingAdjustment = 2
            CoolDown          = 300
          }
        }
        Trigger = {
          CloudWatchAlarmDefinition = {
            ComparisonOperator = "LESS_THAN"
            EvaluationPeriods  = 1
            MetricName         = "YARNMemoryAvailablePercentage"
            Namespace          = "AWS/ElasticMapReduce"
            Period             = 300
            Threshold          = 15
            Statistic          = "AVERAGE"
            Unit               = "PERCENT"
            Dimensions         = [{ Key = "JobFlowId", Value = aws_emr_cluster.streaming.id }]
          }
        }
      },
      {
        Name        = "ScaleInOnHighYARNMemory"
        Description = "Remove nodes when available YARN memory exceeds 75%"
        Action = {
          SimpleScalingPolicyConfiguration = {
            AdjustmentType    = "CHANGE_IN_CAPACITY"
            ScalingAdjustment = -2
            CoolDown          = 300
          }
        }
        Trigger = {
          CloudWatchAlarmDefinition = {
            ComparisonOperator = "GREATER_THAN"
            EvaluationPeriods  = 1
            MetricName         = "YARNMemoryAvailablePercentage"
            Namespace          = "AWS/ElasticMapReduce"
            Period             = 300
            Threshold          = 75
            Statistic          = "AVERAGE"
            Unit               = "PERCENT"
            Dimensions         = [{ Key = "JobFlowId", Value = aws_emr_cluster.streaming.id }]
          }
        }
      }
    ]
  })
}
