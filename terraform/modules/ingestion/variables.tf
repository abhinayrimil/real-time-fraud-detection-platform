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

variable "batch_size" {
  description = "SQS event-source-mapping batch size — larger batches within the latency budget cut Lambda invocation count/cost."
  type        = number
  default     = 100
}

variable "max_batching_window_seconds" {
  type    = number
  default = 5
}

variable "log_retention_days" {
  type    = number
  default = 30
}

variable "raw_retention_days" {
  description = "How long raw transaction JSON is kept before expiring, after IA/Glacier tiering. Set to your compliance window."
  type        = number
  default     = 400
}

variable "tags" {
  type    = map(string)
  default = {}
}
