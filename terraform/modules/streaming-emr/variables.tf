variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "vpc_subnet_id" {
  description = "EMR launches into a single subnet (multi-AZ HA comes from multi-master, not multi-subnet, for a single cluster)."
  type        = string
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

variable "features_table_name" {
  type = string
}

variable "features_table_arn" {
  type = string
}

variable "release_label" {
  type    = string
  default = "emr-7.1.0"
}

variable "enable_multi_master" {
  description = "3 master nodes instead of 1 — removes the streaming pipeline's single point of failure. Costs 2 extra master nodes; recommended for prod, off by default for dev/staging."
  type        = bool
  default     = false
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
  description = "On-demand — core nodes hold HDFS/state, need stability, not a spot candidate."
  type        = number
  default     = 2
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
  description = "Spot bid price for task nodes (stateless, safe to interrupt). Empty string = on-demand."
  type        = string
  default     = ""
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
