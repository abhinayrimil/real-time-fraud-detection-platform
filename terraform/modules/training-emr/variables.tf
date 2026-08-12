variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "vpc_subnet_id" {
  type = string
}

variable "emr_security_group_id" {
  type = string
}

variable "kms_key_id" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "raw_bucket_name" {
  type = string
}

variable "raw_bucket_arn" {
  type = string
}

variable "processed_bucket_name" {
  type = string
}

variable "processed_bucket_arn" {
  type = string
}

variable "model_bucket_name" {
  type = string
}

variable "model_bucket_arn" {
  type = string
}

variable "release_label" {
  type    = string
  default = "emr-7.1.0"
}

variable "master_instance_type" {
  type    = string
  default = "m5.xlarge"
}

variable "core_instance_type" {
  type    = string
  default = "m5.xlarge"
}

variable "core_instance_count" {
  type    = number
  default = 2
}

variable "task_instance_type" {
  type    = string
  default = "m5.xlarge"
}

variable "task_instance_count" {
  type    = number
  default = 2
}

variable "task_spot_bid_price" {
  type    = string
  default = ""
}

variable "schedule_expression" {
  description = "EventBridge schedule for the nightly training run."
  type        = string
  default     = "cron(0 2 * * ? *)"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
