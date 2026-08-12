output "table_name" {
  value = aws_dynamodb_table.features.name
}

output "table_arn" {
  value = aws_dynamodb_table.features.arn
}

output "function_name" {
  value = aws_lambda_function.feature_updater.function_name
}
