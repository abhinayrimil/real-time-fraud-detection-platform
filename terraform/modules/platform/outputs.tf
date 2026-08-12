output "scoring_api_endpoint" {
  value = module.scoring.api_endpoint
}

output "raw_bucket" {
  value = module.ingestion.raw_bucket
}

output "processed_bucket" {
  value = module.streaming_emr.processed_bucket
}

output "model_bucket" {
  value = module.scoring.model_bucket
}

output "features_table" {
  value = module.feature_store.table_name
}
