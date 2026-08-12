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
  default = "prod"
}

variable "azs" {
  type    = list(string)
  default = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.2.1.0/24", "10.2.2.0/24", "10.2.3.0/24"]
}

variable "enable_multi_master" {
  description = "3 master nodes — removes the streaming pipeline's SPOF. On in prod."
  type        = bool
  default     = true
}

variable "streaming_core_instance_count" {
  type    = number
  default = 4
}

variable "streaming_task_instance_count" {
  type    = number
  default = 4
}

variable "streaming_task_spot_bid_price" {
  type    = string
  default = "" # on-demand for task nodes too in prod, unless cost pressure says otherwise
}

variable "training_core_instance_count" {
  type    = number
  default = 4
}

variable "training_task_instance_count" {
  type    = number
  default = 4
}

variable "training_task_spot_bid_price" {
  type    = string
  default = "0.15"
}

variable "training_schedule_expression" {
  type    = string
  default = "cron(0 2 * * ? *)"
}

variable "enable_scoring_provisioned_concurrency" {
  description = "Scoring sits on the sub-second critical path in prod — worth the standing cost."
  type        = bool
  default     = true
}

variable "alert_email" {
  type    = string
  default = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 5000
}

variable "raw_retention_days" {
  type    = number
  default = 400
}

variable "log_retention_days" {
  type    = number
  default = 90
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
