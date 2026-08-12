output "trigger_function_name" {
  value = aws_lambda_function.trigger.function_name
}

output "schedule_rule_arn" {
  value = aws_cloudwatch_event_rule.nightly.arn
}
