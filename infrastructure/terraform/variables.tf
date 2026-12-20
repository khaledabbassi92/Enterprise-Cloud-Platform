variable "aws_region" {
  description = "AWS region used by the LocalStack environment"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Prefix for platform resource names; keep it DNS-compatible"
  type        = string
  default     = "enterprise-platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "project_name must be 3-31 lowercase letters, numbers, or hyphens and start with a letter."
  }
}

variable "environment" {
  description = "Target deployment environment tag (local, staging, prod)"
  type        = string
  default     = "local"
}

variable "force_destroy_bucket" {
  description = "Allow destroying non-empty artifact bucket (keep false outside local)"
  type        = bool
  default     = true
}

variable "localstack_endpoint" {
  description = "LocalStack edge endpoint; this configuration is intentionally local-only"
  type        = string
  default     = "http://localhost:4566"
}
