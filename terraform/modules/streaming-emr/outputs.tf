output "cluster_id" {
  value = aws_emr_cluster.streaming.id
}

output "processed_bucket" {
  value = aws_s3_bucket.processed.bucket
}

output "processed_bucket_arn" {
  value = aws_s3_bucket.processed.arn
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.emr.name
}
