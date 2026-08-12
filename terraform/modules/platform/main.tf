# Wires every subsystem module together for one environment. Each
# terraform/envs/{dev,staging,prod} root just instantiates this module with
# environment-specific variables — avoids tripling ~9 module blocks of
# wiring across three near-identical env root configs.

locals {
  tags = merge(var.tags, { Project = var.project, Environment = var.environment })
}

module "kms" {
  source      = "../../modules/kms"
  project     = var.project
  environment = var.environment
  tags        = local.tags
}

module "network" {
  source               = "../../modules/network"
  project              = var.project
  environment          = var.environment
  azs                  = var.azs
  private_subnet_cidrs = var.private_subnet_cidrs
  tags                 = local.tags
}

module "ingestion" {
  source             = "../../modules/ingestion"
  project            = var.project
  environment        = var.environment
  kms_key_id         = module.kms.key_id
  kms_key_arn        = module.kms.key_arn
  raw_retention_days = var.raw_retention_days
  log_retention_days = var.log_retention_days
  tags               = local.tags
}

module "feature_store" {
  source             = "../../modules/feature-store"
  project            = var.project
  environment        = var.environment
  kms_key_id         = module.kms.key_id
  kms_key_arn        = module.kms.key_arn
  raw_bucket_arn     = module.ingestion.raw_bucket_arn
  raw_bucket_name    = module.ingestion.raw_bucket
  sns_topic_arn      = module.ingestion.sns_topic_arn
  billing_mode       = var.feature_store_billing_mode
  log_retention_days = var.log_retention_days
  tags               = local.tags
}

module "streaming_emr" {
  source                = "../../modules/streaming-emr"
  project               = var.project
  environment           = var.environment
  vpc_subnet_id         = module.network.private_subnet_ids[0]
  emr_security_group_id = module.network.emr_security_group_id
  kms_key_id            = module.kms.key_id
  kms_key_arn           = module.kms.key_arn
  raw_bucket_name       = module.ingestion.raw_bucket
  raw_bucket_arn        = module.ingestion.raw_bucket_arn
  features_table_name   = module.feature_store.table_name
  features_table_arn    = module.feature_store.table_arn
  enable_multi_master   = var.enable_multi_master
  core_instance_count   = var.streaming_core_instance_count
  task_instance_count   = var.streaming_task_instance_count
  task_spot_bid_price   = var.streaming_task_spot_bid_price
  log_retention_days    = var.log_retention_days
  tags                  = local.tags
}

module "ecr" {
  source      = "../../modules/ecr"
  project     = var.project
  environment = var.environment
  kms_key_arn = module.kms.key_arn
  tags        = local.tags
}

module "scoring" {
  source                         = "../../modules/scoring"
  project                        = var.project
  environment                    = var.environment
  kms_key_id                     = module.kms.key_id
  kms_key_arn                    = module.kms.key_arn
  features_table_name            = module.feature_store.table_name
  features_table_arn             = module.feature_store.table_arn
  ecr_repository_url             = module.ecr.repository_url
  image_tag                      = var.scoring_image_tag
  enable_provisioned_concurrency = var.enable_scoring_provisioned_concurrency
  log_retention_days             = var.log_retention_days
  tags                           = local.tags
}

module "training_emr" {
  source                = "../../modules/training-emr"
  project               = var.project
  environment           = var.environment
  vpc_subnet_id         = module.network.private_subnet_ids[0]
  emr_security_group_id = module.network.emr_security_group_id
  kms_key_id            = module.kms.key_id
  kms_key_arn           = module.kms.key_arn
  raw_bucket_name       = module.ingestion.raw_bucket
  raw_bucket_arn        = module.ingestion.raw_bucket_arn
  processed_bucket_name = module.streaming_emr.processed_bucket
  processed_bucket_arn  = module.streaming_emr.processed_bucket_arn
  model_bucket_name     = module.scoring.model_bucket
  model_bucket_arn      = module.scoring.model_bucket_arn
  core_instance_count   = var.training_core_instance_count
  task_instance_count   = var.training_task_instance_count
  task_spot_bid_price   = var.training_task_spot_bid_price
  schedule_expression   = var.training_schedule_expression
  log_retention_days    = var.log_retention_days
  tags                  = local.tags
}

module "monitoring" {
  source         = "../../modules/monitoring"
  project        = var.project
  environment    = var.environment
  kms_key_id     = module.kms.key_id
  sqs_queue_name = module.ingestion.queue_name
  lambda_function_names = [
    module.ingestion.ingest_function_name,
    module.feature_store.function_name,
    module.scoring.scoring_function_name,
    module.training_emr.trigger_function_name,
  ]
  emr_cluster_ids         = [module.streaming_emr.cluster_id]
  streaming_emr_log_group = module.streaming_emr.log_group_name
  scoring_function_name   = module.scoring.scoring_function_name
  features_table_name     = module.feature_store.table_name
  alert_email             = var.alert_email
  monthly_budget_usd      = var.monthly_budget_usd
  tags                    = local.tags
}

module "audit" {
  source                 = "../../modules/audit"
  project                = var.project
  environment            = var.environment
  kms_key_arn            = module.kms.key_arn
  data_event_bucket_arns = [module.ingestion.raw_bucket_arn, module.scoring.model_bucket_arn]
  tags                   = local.tags
}
