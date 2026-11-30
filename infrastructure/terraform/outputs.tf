output "s3_bucket_name" {
  description = "Name of the local artifact bucket."
  value       = aws_s3_bucket.artifacts.bucket
}

output "sqs_queue_url" {
  description = "URL of the local event queue."
  value       = aws_sqs_queue.events.url
}

output "dynamodb_table_name" {
  description = "Name of the local metadata table."
  value       = aws_dynamodb_table.metadata.name
}
