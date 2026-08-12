variable "project" {
  type    = string
  default = "fraud-detection"
}

variable "environment" {
  type = string
}

variable "azs" {
  type = list(string)
}

variable "private_subnet_cidrs" {
  type = list(string)
}

# --- Cost/HA knobs that differ per environment ---

variable "enable_multi_master" {
  type    = bool
  default = false
}

variable "streaming_core_instance_count" {
  type    = number
  default = 2
}

variable "streaming_task_instance_count" {
  type    = number
  default = 2
}

variable "streaming_task_spot_bid_price" {
  type    = string
  default = ""
}

variable "training_core_instance_count" {
  type    = number
  default = 2
}

variable "training_task_instance_count" {
  type    = number
  default = 2
}

variable "training_task_spot_bid_price" {
  type    = string
  default = ""
}

variable "training_schedule_expression" {
  type    = string
  default = "cron(0 2 * * ? *)"
}

variable "enable_scoring_provisioned_concurrency" {
  type    = bool
  default = false
}

variable "alert_email" {
  type    = string
  default = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 500
}

variable "raw_retention_days" {
  type    = number
  default = 400
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "scoring_image_tag" {
  description = "Scoring Lambda container image tag — bumped by CI on each image push."
  type        = string
  default     = "latest"
}

variable "feature_store_billing_mode" {
  description = "PAY_PER_REQUEST (default) or PROVISIONED for the FraudFeatureStore table."
  type        = string
  default     = "PAY_PER_REQUEST"
}
