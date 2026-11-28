
output "s3_bucket_name" {
  value = aws_s3_bucket.platform_artifacts.id
}

output "dynamodb_table_name" {
  value = aws_dynamodb_table.platform_metadata.name
}

output "sqs_queue_name" {
  value = aws_sqs_queue.platform_events.name
}

output "platform_region" {
  value = var.aws_region
}
