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
  description = "Pinned per FINSEC-FRAUD-RT-01 (emr-6.15.0 / Spark 3.4)."
  type        = string
  default     = "emr-6.15.0"
}

variable "enable_multi_master" {
  description = "3 master nodes instead of 1 — removes the streaming pipeline's single point of failure. Costs 2 extra master nodes; recommended for prod, off by default for dev/staging. Spec's baseline is a single r5.xlarge master; this stays an opt-in on top of that."
  type        = bool
  default     = false
}

variable "master_instance_type" {
  type    = string
  default = "r5.xlarge"
}

variable "core_instance_type" {
  type    = string
  default = "r5.2xlarge"
}

variable "core_instance_count" {
  description = "On-demand — core nodes hold HDFS/state, need stability, not a spot candidate. Spec: 2x r5.2xlarge."
  type        = number
  default     = 2
}

variable "task_instance_type" {
  type    = string
  default = "r5.2xlarge"
}

variable "task_instance_count" {
  description = "Initial task count — must equal task_min_capacity, autoscaling policy takes it from there."
  type        = number
  default     = 2
}

variable "task_min_capacity" {
  type    = number
  default = 2
}

variable "task_max_capacity" {
  description = "Spec: autoscale 2-20x r5.2xlarge task nodes."
  type        = number
  default     = 20
}

variable "task_spot_bid_price" {
  description = "Spot bid price for task nodes (stateless, safe to interrupt). Empty string = on-demand. Spec targets 80% spot allocation for task capacity — an exact spot/on-demand blend needs EMR Instance Fleets (a different cluster topology than the Instance Groups used here); this skeleton runs the task group fully spot-priced instead, which is the simpler and cheaper default. See streaming-emr/main.tf."
  type        = string
  default     = "0.20"
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "tags" {
  type    = map(string)
  default = {}
}
