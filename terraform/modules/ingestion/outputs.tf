output "raw_bucket" {
  value = aws_s3_bucket.raw.bucket
}

output "raw_bucket_arn" {
  value = aws_s3_bucket.raw.arn
}

output "sns_topic_arn" {
  value = aws_sns_topic.transaction_ingested.arn
}

output "queue_url" {
  value = aws_sqs_queue.main.id
}

output "queue_arn" {
  value = aws_sqs_queue.main.arn
}

output "dlq_arn" {
  value = aws_sqs_queue.dlq.arn
}

output "ingest_function_name" {
  value = aws_lambda_function.ingest.function_name
}

output "queue_name" {
  value = aws_sqs_queue.main.name
}
