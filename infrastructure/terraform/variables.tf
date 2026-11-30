variable "aws_region" {
<<<<<<< HEAD
  description = "AWS region used by the LocalStack provider."
=======
  description = "AWS region used by the LocalStack environment"
>>>>>>> origin/main
  type        = string
  default     = "us-east-1"
}

<<<<<<< HEAD
variable "localstack_endpoint" {
  description = "LocalStack edge endpoint."
  type        = string
  default     = "http://localhost:4566"
}

variable "project_name" {
  description = "Prefix used for resource names."
  type        = string
  default     = "enterprise-platform"
}
=======
variable "project_name" {
  description = "Prefix for platform resource names; keep it DNS-compatible"
  type        = string
  default     = "enterprise-platform"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.project_name))
    error_message = "project_name must be 3-31 lowercase letters, numbers, or hyphens and start with a letter."
  }
}

variable "localstack_endpoint" {
  description = "LocalStack edge endpoint; this configuration is intentionally local-only"
  type        = string
  default     = "http://localhost:4566"
}
>>>>>>> origin/main
