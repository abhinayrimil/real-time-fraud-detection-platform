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

resource "aws_cloudwatch_metric_alarm" "sqs_age" {
  alarm_name          = "${var.project}-${var.environment}-ingest-queue-age"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 3
  metric_name         = "ApproximateAgeOfOldestMessage"
  namespace           = "AWS/SQS"
  period              = 60
  statistic           = "Maximum"
  threshold           = 60
  alarm_description   = "Ingest queue backlog growing — consumer (ingest Lambda) falling behind."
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
  threshold           = 900 # sub-second SLA path (scoring) uses a tighter alarm below; this is the general ceiling
  alarm_description   = "${each.key} Lambda p99 duration is elevated."
  alarm_actions       = [aws_sns_topic.ops.arn]

  dimensions = {
    FunctionName = each.key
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
  alarm_description   = "Streaming batch duration exceeds the sub-second fraud-decision SLA."
  alarm_actions       = [aws_sns_topic.ops.arn]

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
