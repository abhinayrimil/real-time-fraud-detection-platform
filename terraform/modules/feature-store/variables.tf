variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "kms_key_id" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "raw_bucket_arn" {
  description = "Raw-zone S3 bucket ARN (feature-updater Lambda needs read access to fetch the transaction it was notified about)."
  type        = string
}

variable "sns_topic_arn" {
  type = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "raw_bucket_name" {
  type = string
}
