output "s3_bucket_name" {
  description = "Artifact bucket name"
  value       = module.platform_artifacts.id
}

output "dynamodb_table_name" {
  description = "Metadata table name"
  value       = module.platform_metadata.name
}

output "sqs_queue_name" {
  description = "Platform event queue name"
  value       = module.platform_events.name
}

output "sqs_queue_url" {
  description = "Platform event queue URL"
  value       = module.platform_events.url
}

output "platform_region" {
  description = "Configured emulated AWS region"
  value       = var.aws_region
}

output "localstack_endpoint" {
  description = "Local AWS-compatible endpoint"
  value       = var.localstack_endpoint
}
