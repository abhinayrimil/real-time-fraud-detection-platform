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

variable "billing_mode" {
  description = "PAY_PER_REQUEST (default) or PROVISIONED. PROVISIONED enables the read/write autoscaling target+policy below."
  type        = string
  default     = "PAY_PER_REQUEST"
  validation {
    condition     = contains(["PAY_PER_REQUEST", "PROVISIONED"], var.billing_mode)
    error_message = "billing_mode must be PAY_PER_REQUEST or PROVISIONED."
  }
}

variable "provisioned_read_capacity" {
  type    = number
  default = 50
}

variable "provisioned_write_capacity" {
  type    = number
  default = 50
}

variable "autoscaling_max_capacity" {
  type    = number
  default = 4000
}
