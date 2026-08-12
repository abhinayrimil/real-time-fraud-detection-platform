terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  # Partial config — bucket/key/region/dynamodb_table supplied via
  # -backend-config=backend.hcl (see backend.hcl.example and README).
  backend "s3" {}
}

provider "aws" {
  region = var.region
}

module "platform" {
  source = "../../modules/platform"

  project                                = var.project
  environment                            = var.environment
  azs                                    = var.azs
  private_subnet_cidrs                   = var.private_subnet_cidrs
  enable_multi_master                    = var.enable_multi_master
  streaming_core_instance_count          = var.streaming_core_instance_count
  streaming_task_instance_count          = var.streaming_task_instance_count
  streaming_task_spot_bid_price          = var.streaming_task_spot_bid_price
  training_core_instance_count           = var.training_core_instance_count
  training_task_instance_count           = var.training_task_instance_count
  training_task_spot_bid_price           = var.training_task_spot_bid_price
  training_schedule_expression           = var.training_schedule_expression
  enable_scoring_provisioned_concurrency = var.enable_scoring_provisioned_concurrency
  alert_email                            = var.alert_email
  monthly_budget_usd                     = var.monthly_budget_usd
  raw_retention_days                     = var.raw_retention_days
  log_retention_days                     = var.log_retention_days
  scoring_image_tag                      = var.scoring_image_tag
  feature_store_billing_mode             = var.feature_store_billing_mode
  tags                                   = var.tags
}

output "scoring_api_endpoint" {
  value = module.platform.scoring_api_endpoint
}
