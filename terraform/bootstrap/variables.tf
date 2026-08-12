variable "region" {
  description = "AWS region for the Terraform state backend."
  type        = string
  default     = "us-east-1"
}

variable "project" {
  description = "Project name, used as a naming prefix."
  type        = string
  default     = "fraud-detection"
}

variable "account_suffix" {
  description = "Unique suffix (e.g. AWS account ID) to make the state bucket name globally unique."
  type        = string
}
