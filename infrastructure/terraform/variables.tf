
variable "aws_region" {
  description = "AWS region used by the local platform"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Enterprise cloud platform identifier"
  type        = string
  default     = "enterprise-platform"
}
