variable "region" {
  type    = string
  default = "us-east-1"
}

variable "project" {
  type    = string
  default = "fraud-detection"
}

variable "environment" {
  type    = string
  default = "staging"
}

variable "azs" {
  type    = list(string)
  default = ["us-east-1a", "us-east-1b"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.1.1.0/24", "10.1.2.0/24"]
}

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
  default = 1
}

variable "streaming_task_spot_bid_price" {
  type    = string
  default = "0.10"
}

variable "training_core_instance_count" {
  type    = number
  default = 2
}

variable "training_task_instance_count" {
  type    = number
  default = 1
}

variable "training_task_spot_bid_price" {
  type    = string
  default = "0.10"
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
  default = 180
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = { ManagedBy = "terraform" }
}

variable "scoring_image_tag" {
  type    = string
  default = "latest"
}

variable "feature_store_billing_mode" {
  type    = string
  default = "PAY_PER_REQUEST"
}
