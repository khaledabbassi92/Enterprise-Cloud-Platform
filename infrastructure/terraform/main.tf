resource "aws_s3_bucket" "platform_artifacts" {
  bucket        = "${var.project_name}-artifacts"
  force_destroy = true

  tags = {
    Project     = var.project_name
    Environment = "local"
    ManagedBy   = "Terraform"
  }
}

resource "aws_s3_bucket_public_access_block" "platform_artifacts" {
  bucket                  = aws_s3_bucket.platform_artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "artifacts_versioning" {
  bucket = aws_s3_bucket.platform_artifacts.id

  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "artifacts_encryption" {
  bucket = aws_s3_bucket.platform_artifacts.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "artifacts_lifecycle" {
  bucket = aws_s3_bucket.platform_artifacts.id

  rule {
    id     = "expire-artifacts"
    status = "Enabled"

    filter {}

    expiration {
      days = 365
    }

    noncurrent_version_expiration {
      noncurrent_days = 90
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}
resource "aws_dynamodb_table" "platform_metadata" {
  name         = "${var.project_name}-metadata"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  tags = {
    Project     = var.project_name
    Environment = "local"
    ManagedBy   = "Terraform"
  }
}

resource "aws_sqs_queue" "platform_events" {
  name                       = "${var.project_name}-events"
  message_retention_seconds  = 345600
  visibility_timeout_seconds = 30
  sqs_managed_sse_enabled    = true

  tags = {
    Project     = var.project_name
    Environment = "local"
    ManagedBy   = "Terraform"
  }
}
