variable "project" {
  type = string
}

variable "environment" {
  type = string
}

variable "kms_key_arn" {
  type = string
}

variable "untagged_expire_days" {
  type    = number
  default = 14
}

variable "tags" {
  type    = map(string)
  default = {}
}
