output "model_bucket" {
  value = aws_s3_bucket.model.bucket
}

output "model_bucket_arn" {
  value = aws_s3_bucket.model.arn
}

output "api_endpoint" {
  value = aws_apigatewayv2_api.scoring.api_endpoint
}

output "scoring_function_name" {
  value = aws_lambda_function.scoring.function_name
}
