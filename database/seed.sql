-- Idempotent seed data for local development and integration testing
INSERT INTO items (id, title, description, status, priority)
VALUES
  (
    '11111111-1111-4111-8111-111111111101',
    'Provision VPC and Private Subnets',
    'Set up multi-AZ VPC with public ALB subnets and private ECS/RDS subnets.',
    'DONE',
    'HIGH'
  ),
  (
    '11111111-1111-4111-8111-111111111102',
    'Configure RDS PostgreSQL Secrets',
    'Store RDS credentials in AWS Secrets Manager with automatic rotation enabled.',
    'IN_PROGRESS',
    'HIGH'
  ),
  (
    '11111111-1111-4111-8111-111111111103',
    'Deploy ECS Fargate GraphQL Service',
    'Run private Apollo Server container behind an internal Application Load Balancer.',
    'TODO',
    'MEDIUM'
  ),
  (
    '11111111-1111-4111-8111-111111111104',
    'Verify Lambda Canary Rollback',
    'Test CloudWatch alarm triggers for SAM DeploymentPreference rollback.',
    'TODO',
    'LOW'
  )
ON CONFLICT (id) DO NOTHING;
