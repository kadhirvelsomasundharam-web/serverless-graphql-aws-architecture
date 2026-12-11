output "vpc_id" {
  description = "VPC ID"
  value       = aws_vpc.main.id
}

output "private_app_subnet_ids" {
  description = "Private application subnet IDs for SAM Lambda VpcConfig and ECS Fargate"
  value       = aws_subnet.private_app[*].id
}

output "lambda_security_group_id" {
  description = "Lambda security group ID to pass to SAM PrivateSubnetIds/LambdaSecurityGroupId"
  value       = aws_security_group.lambda.id
}

output "db_secret_arn" {
  description = "Secrets Manager ARN containing RDS PostgreSQL credentials"
  value       = aws_secretsmanager_secret.db_credentials.arn
}

output "rds_endpoint" {
  description = "RDS PostgreSQL primary hostname"
  value       = aws_db_instance.primary.address
}

output "internal_alb_graphql_url" {
  description = "Internal ALB GraphQL endpoint URL for FargateGraphqlUrl SAM parameter"
  value       = "http://${aws_lb.internal_alb.dns_name}/graphql"
}

output "ecr_repository_url" {
  description = "ECR repository URL for graphql-fargate Docker image"
  value       = aws_ecr_repository.graphql_fargate.repository_url
}

output "ecs_cluster_name" {
  description = "ECS Fargate cluster name"
  value       = aws_ecs_cluster.main.name
}

output "ecs_service_name" {
  description = "ECS Fargate service name"
  value       = aws_ecs_service.graphql_fargate.name
}

output "ecs_task_definition_family" {
  description = "ECS task definition family name"
  value       = aws_ecs_task_definition.graphql_fargate.family
}

output "frontend_s3_bucket" {
  description = "Private S3 bucket name for React frontend static assets"
  value       = aws_s3_bucket.frontend.id
}

output "cloudfront_distribution_id" {
  description = "CloudFront distribution ID for cache invalidation (empty while enable_cloudfront = false)"
  value       = try(aws_cloudfront_distribution.frontend[0].id, "")
}

output "cloudfront_url" {
  description = "HTTPS CloudFront URL for the React frontend (empty while enable_cloudfront = false)"
  value       = var.enable_cloudfront ? "https://${aws_cloudfront_distribution.frontend[0].domain_name}" : ""
}

output "github_actions_role_arn" {
  description = "IAM Role ARN assumed by GitHub Actions via OIDC"
  value       = aws_iam_role.github_actions.arn
}

output "alerts_sns_topic_arn" {
  description = "SNS Topic ARN for CloudWatch operational alarms"
  value       = aws_sns_topic.alerts.arn
}
