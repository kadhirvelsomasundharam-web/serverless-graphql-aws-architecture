variable "project_name" {
  description = "Project prefix for resource naming"
  type        = string
  default     = "graphql-serverless"
}

variable "environment" {
  description = "Deployment environment (dev, staging, prod)"
  type        = string
  default     = "dev"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "aws_region" {
  description = "AWS region for deployment"
  type        = string
  default     = "us-east-1"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.20.0.0/16"
}

variable "db_name" {
  description = "Initial PostgreSQL database name"
  type        = string
  default     = "itemsdb"
}

variable "db_username" {
  description = "Master username for RDS PostgreSQL"
  type        = string
  default     = "postgres"
}

variable "db_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t4g.micro"
}

variable "db_allocated_storage" {
  description = "Initial RDS storage in GiB"
  type        = number
  default     = 20
}

variable "db_max_allocated_storage" {
  description = "Maximum RDS autoscaling storage in GiB"
  type        = number
  default     = 100
}

variable "enable_read_replica" {
  description = "Provision an encrypted RDS PostgreSQL read replica in private subnets"
  type        = bool
  default     = false
}

variable "fargate_cpu" {
  description = "ECS Fargate task CPU units"
  type        = number
  default     = 256
}

variable "fargate_memory" {
  description = "ECS Fargate task memory in MiB"
  type        = number
  default     = 512
}

variable "fargate_desired_count" {
  description = "Desired number of ECS Fargate tasks"
  type        = number
  default     = 2
}

variable "fargate_min_capacity" {
  description = "Minimum ECS Fargate auto scaling capacity"
  type        = number
  default     = 1
}

variable "fargate_max_capacity" {
  description = "Maximum ECS Fargate auto scaling capacity"
  type        = number
  default     = 4
}

variable "container_image_tag" {
  description = "Docker image tag in ECR for graphql-fargate"
  type        = string
  default     = "latest"
}

variable "github_repo" {
  description = "GitHub repository in owner/repo format allowed to assume the OIDC deploy role"
  type        = string
  default     = "owner/bitcot-devops-assessment"
}

variable "create_github_oidc_provider" {
  description = "Whether to create the GitHub Actions OIDC provider (set false if it already exists in the account)"
  type        = bool
  default     = true
}

variable "alert_email" {
  description = "Optional email address subscribed to the CloudWatch alerts SNS topic"
  type        = string
  default     = ""
}
