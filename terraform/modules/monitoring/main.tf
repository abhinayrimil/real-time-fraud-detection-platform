# --- Ops SNS topic ---

resource "aws_sns_topic" "ops" {
  name              = "${var.project}-${var.environment}-ops-alerts"
  kms_master_key_id = var.kms_key_id
  tags              = var.tags
}

resource "aws_sns_topic_subscription" "ops_email" {
  count     = var.alert_email != "" ? 1 : 0
  topic_arn = aws_sns_topic.ops.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# --- SQS: oldest-message-age alarm (backlog / consumer falling behind) ---
# FINSEC-FRAUD-RT-01 SLA matrix: warning >5s, critical >15s — alarms here
# fire at the critical threshold (single-tier, same ops topic either way).

resource "aws_cloudwatch_metric_alarm" "sqs_age" {
  alarm_name          = "${var.project}-${var.environment}-ingest-queue-age"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "ApproximateAgeOfOldestMessage"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 15
  alarm_description   = "Ingest queue backlog growing — consumer (ingest Lambda) falling behind. Critical SLA threshold (warning tier is 5s)."
  alarm_actions       = [aws_sns_topic.ops.arn]
  ok_actions          = [aws_sns_topic.ops.arn]

  dimensions = {
    QueueName = var.sqs_queue_name
  }

  tags = var.tags
}

# --- Lambda: Errors + Duration per function ---

resource "aws_cloudwatch_metric_alarm" "lambda_errors" {
  for_each            = toset(var.lambda_function_names)
  alarm_name          = "${var.project}-${var.environment}-${each.key}-errors"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "Errors"
  namespace           = "AWS/Lambda"
  period              = 300
  statistic           = "Sum"
  threshold           = 0
  alarm_description   = "${each.key} Lambda is erroring."
  alarm_actions       = [aws_sns_topic.ops.arn]
  ok_actions          = [aws_sns_topic.ops.arn]

  dimensions = {
    FunctionName = each.key
  }

  tags = var.tags
}

resource "aws_cloudwatch_metric_alarm" "lambda_duration" {
  for_each            = toset(var.lambda_function_names)
  alarm_name          = "${var.project}-${var.environment}-${each.key}-duration"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "Duration"
  namespace           = "AWS/Lambda"
  period              = 60
  extended_statistic  = "p99"
  threshold           = 900 # generic ceiling for the async Lambdas — scoring's tighter SLA alarm is separate, below
  alarm_description   = "${each.key} Lambda p99 duration is elevated."
  alarm_actions       = [aws_sns_topic.ops.arn]

  dimensions = {
    FunctionName = each.key
  }

  tags = var.tags
}

# Scoring Lambda's own P99 SLA alarm — FINSEC-FRAUD-RT-01: warning >70ms,
# critical >120ms (target end-to-end path is <100ms). Separate from the
# generic lambda_duration alarm above because scoring is the one function
# on the synchronous, sub-100ms-budget critical path; the async Lambdas
# (ingest, feature-updater, training-trigger) don't share that SLA.
resource "aws_cloudwatch_metric_alarm" "scoring_p99_sla" {
  alarm_name          = "${var.project}-${var.environment}-scoring-p99-sla"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "Duration"
  namespace           = "AWS/Lambda"
  period              = 60
  extended_statistic  = "p99"
  threshold           = 120
  alarm_description   = "Scoring Lambda p99 exceeds the 120ms critical SLA threshold (warning tier is 70ms)."
  alarm_actions       = [aws_sns_topic.ops.arn]

  dimensions = {
    FunctionName = var.scoring_function_name
  }

  tags = var.tags
}

# --- EMR: step failure via EventBridge ---

resource "aws_cloudwatch_event_rule" "emr_step_failed" {
  name = "${var.project}-${var.environment}-emr-step-failed"

  event_pattern = jsonencode({
    source      = ["aws.emr"]
    detail-type = ["EMR Step Status Change"]
    detail = {
      state     = ["FAILED"]
      clusterId = var.emr_cluster_ids
    }
  })

  tags = var.tags
}

resource "aws_cloudwatch_event_target" "emr_step_failed_to_sns" {
  rule = aws_cloudwatch_event_rule.emr_step_failed.name
  arn  = aws_sns_topic.ops.arn
}

resource "aws_sns_topic_policy" "allow_eventbridge" {
  arn = aws_sns_topic.ops.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowEventBridgePublish"
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = aws_sns_topic.ops.arn
    }]
  })
}

# --- Streaming batch duration over SLA ---
# ponytail: assumes Spark structured-streaming progress logs contain a
# `"durationMs":<n>` field in the driver log stream. Real log format should
# be confirmed against the actual EMR release's log4j config before relying
# on this in production — upgrade path is a custom log4j JSON layout if the
# default format doesn't match.

resource "aws_cloudwatch_log_metric_filter" "batch_duration" {
  name           = "${var.project}-${var.environment}-streaming-batch-duration"
  log_group_name = var.streaming_emr_log_group
  pattern        = "\"durationMs\""

  metric_transformation {
    name      = "StreamingBatchDurationMs"
    namespace = "${var.project}/${var.environment}"
    value     = "$.durationMs"
  }
}

resource "aws_cloudwatch_metric_alarm" "batch_duration_sla" {
  alarm_name          = "${var.project}-${var.environment}-streaming-batch-duration-sla"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = aws_cloudwatch_log_metric_filter.batch_duration.metric_transformation[0].name
  namespace           = aws_cloudwatch_log_metric_filter.batch_duration.metric_transformation[0].namespace
  period              = 60
  statistic           = "Average"
  threshold           = var.batch_duration_sla_ms
  alarm_description   = "Streaming processingDelay exceeds the critical SLA threshold (warning tier is 1500ms)."
  alarm_actions       = [aws_sns_topic.ops.arn]

  tags = var.tags
}

# --- DynamoDB: throttled requests on the feature store ---
# FINSEC-FRAUD-RT-01: warning >5/min, critical >50/min. Throttling here
# means scoring reads are getting rejected — directly threatens the
# sub-100ms decision SLA, not just a background-job concern.

resource "aws_cloudwatch_metric_alarm" "dynamodb_throttled" {
  alarm_name          = "${var.project}-${var.environment}-features-throttled-requests"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 1
  metric_name         = "ThrottledRequests"
  namespace           = "AWS/DynamoDB"
  period              = 60
  statistic           = "Sum"
  threshold           = 5
  alarm_description   = "FraudFeatureStore is throttling requests — warning tier (5/min); critical tier is 50/min."
  alarm_actions       = [aws_sns_topic.ops.arn]

  dimensions = {
    TableName = var.features_table_name
  }

  tags = var.tags
}

# --- Cost: AWS Budgets, reuses the ops SNS topic ---

resource "aws_budgets_budget" "monthly" {
  name         = "${var.project}-${var.environment}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 80
    threshold_type            = "PERCENTAGE"
    notification_type         = "FORECASTED"
    subscriber_sns_topic_arns = [aws_sns_topic.ops.arn]
  }
}
