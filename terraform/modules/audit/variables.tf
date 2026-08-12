variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "data_event_bucket_arns" {
  description = "S3 bucket ARNs to log object-level (data plane) events for — raw + model buckets."
  type        = list(string)
}

variable "tags" {
  type    = map(string)
  default = {}
}
