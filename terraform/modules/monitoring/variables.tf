variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "kms_key_id" {
  type = string
}

variable "sqs_queue_name" {
  type = string
}

variable "lambda_function_names" {
  description = "Lambda functions to alarm on Errors/Duration: ingest, feature-updater, scoring, training-trigger."
  type        = list(string)
}

variable "emr_cluster_ids" {
  description = "EMR cluster IDs (streaming + any others) to alarm on step failure via EventBridge."
  type        = list(string)
}

variable "streaming_emr_log_group" {
  description = "EMR driver log group for the streaming job — used for the batch-duration-over-SLA metric filter."
  type        = string
}

variable "batch_duration_sla_ms" {
  description = "Critical threshold for Spark processingDelay per FINSEC-FRAUD-RT-01 (warning tier is 1500ms)."
  type        = number
  default     = 3000
}

variable "scoring_function_name" {
  description = "Scoring Lambda function name — gets its own tighter P99 SLA alarm, separate from the generic Lambda duration alarm."
  type        = string
}

variable "features_table_name" {
  description = "DynamoDB feature store table name — for the ThrottledRequests alarm."
  type        = string
}

variable "alert_email" {
  description = "Email for ops alerts. Empty = no email subscription (wire up a different subscriber later)."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 500
}

variable "tags" {
  type    = map(string)
  default = {}
}
