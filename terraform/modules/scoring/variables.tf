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

variable "features_table_name" {
  type = string
}

variable "features_table_arn" {
  type = string
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "throttle_burst_limit" {
  type    = number
  default = 200
}

variable "throttle_rate_limit" {
  type    = number
  default = 100
}

variable "enable_provisioned_concurrency" {
  description = "Whether to keep warm Lambda capacity on a schedule. Off by default (dev/staging) — costs money even idle."
  type        = bool
  default     = false
}

variable "peak_provisioned_concurrency" {
  type    = number
  default = 5
}

variable "peak_start_cron" {
  description = "Application Auto Scaling schedule expression for scaling up to peak_provisioned_concurrency."
  type        = string
  default     = "cron(0 8 * * ? *)"
}

variable "peak_end_cron" {
  description = "Schedule expression for scaling back down to 0."
  type        = string
  default     = "cron(0 20 * * ? *)"
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "ecr_repository_url" {
  description = "ECR repository URL for the scoring container image (from the ecr module)."
  type        = string
}

variable "image_tag" {
  description = "Image tag to deploy — bumped by CI on each image push, independent of terraform apply."
  type        = string
  default     = "latest"
}
