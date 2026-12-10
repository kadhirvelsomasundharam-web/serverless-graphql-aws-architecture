# Project Conventions & Agent Guidelines

## Overview
This repository implements a **GraphQL-Based Serverless Architecture with RDS Integration** consisting of:
- `frontend/`: React + Vite + TypeScript client communicating with the GraphQL API via `VITE_GRAPHQL_URL`.
- `backend-lambda/`: Node.js 20 + TypeScript AWS Lambda functions (`queryHandler`, `mutationHandler`, `subscriptionNotifier`) defined with AWS SAM (`template.yaml`), reading RDS credentials from AWS Secrets Manager and routing complex GraphQL operations to the private ECS Fargate service.
- `graphql-fargate/`: Private Node.js 20 + TypeScript Apollo Server running on ECS Fargate inside private subnets, backed by Amazon RDS PostgreSQL.
- `database/`: PostgreSQL schema (`schema.sql`) and seed data (`seed.sql`).

## AWS Dual-Profile & AI Operations Governance
See [docs/AI_OPS_WORKFLOW.md](docs/AI_OPS_WORKFLOW.md) for the full operational workflow.
- **Default CLI Profile (`agy-auditor`)**: Configured with `ReadOnlyAccess` + `SecurityAudit` and an inline explicit `Deny` (`DenySecretPayloads`) blocking `secretsmanager:GetSecretValue`, `secretsmanager:GetRandomPassword`, `ssm:GetParameter`, `ssm:GetParameters`, `ssm:GetParametersByPath`, and `kms:Decrypt`.
- **Execution CLI Profile (`kadhirvel-devops-admin`)**: Configured with `AdministratorAccess` for exclusive use by the human operator via `AWS_PROFILE=kadhirvel-devops-admin`.
- **Mandatory Rules for All AI Agents**:
  - Always perform AWS inspection using the default read-only profile (`agy-auditor`).
  - Never request, switch to, or execute commands with `kadhirvel-devops-admin`.
  - Never run mutating AWS CLI, `terraform apply`/`destroy`, or `sam deploy`/`delete` commands directly.
  - Always generate clear, step-by-step scripts and commands (under `scripts/`) with verification checks for human review and execution.

## AWS Free Plan & Account Constraints (`908244053072`)
- **Region Lock (`ap-southeast-2`)**: AWS Organizations SCP `p-jz2s11ll` restricts account `908244053072` to `ap-southeast-2` (Sydney); other regions fail with `UnauthorizedOperation`.
- **RDS Free Plan Limit**: `aws_db_instance.primary` requires `backup_retention_period = 1` (`var.db_backup_retention_period`); higher values trigger `FreeTierRestrictionError`.
- **RDS PostgreSQL Engine Version (`ap-southeast-2`)**: `16.4` is unavailable in `ap-southeast-2` (available 16.x versions: `16.11`–`16.16`); `var.db_engine_version` defaults to `"16.16"`.
- **CloudFront Verification Gate**: Creating `aws_cloudfront_distribution` returns `AccessDenied` until the pending AWS Support account verification ticket for `908244053072` is approved; use targeted `terraform apply` for RDS + ECS Fargate until verified.

## Security & Secrets Hygiene
- **Never commit AWS credentials, IAM keys, PEM files, or `.env` files.** Only commit `.env.example` templates with placeholder values.
- **Store all runtime secrets (RDS credentials, API keys) in AWS Secrets Manager** or SSM Parameter Store (`SecureString`), never hardcoded in source code, `template.yaml`, or Docker images.
- **Least-Privilege IAM:** Every IAM role and policy must scope `Resource` ARNs and `Action` verbs strictly to what each Lambda function or ECS task requires (no `*` wildcards on resources where specific ARNs exist).
- **Private Network Isolation:** RDS PostgreSQL and the ECS Fargate GraphQL service run in private subnets with no public IP addresses; security groups restrict traffic strictly by source security group and port.

## Infrastructure as Code (IaC)
- Use **AWS SAM** (`backend-lambda/template.yaml`, native CloudFormation) for serverless Lambda functions, API Gateway, CloudWatch Alarms, and CodeDeploy canary rollback configuration.
- Use **Terraform** or **CloudFormation** alongside AWS SAM for foundational networking and stateful resources (VPC, public/private subnets, NAT Gateway, internal ALB, ECS Fargate cluster/service, and RDS PostgreSQL).
- Always configure **CloudWatch Alarms** and **automated rollback** (`DeploymentPreference` alarms in SAM) for production deployments.

## Application Code Standards
- **Node.js 20 + TypeScript** (`strict: true`) across `backend-lambda/` and `graphql-fargate/`.
- Keep application code **clean, minimal, modular, and production-ready**:
  - Use parameterized SQL queries (`$1, $2, ...`) exclusively — never string-concatenate SQL.
  - Validate inputs at GraphQL/handler boundaries and return structured error responses without leaking internal stack traces or credentials.
  - Reuse connection pools (`pg.Pool`) and cache Secrets Manager lookups across warm Lambda invocations.
  - Run `graphql-fargate` containers as a non-root user on `node:20-alpine` with a `/health` endpoint for ALB health checks.
- **Testing & Verification:** Every package must include unit tests (Vitest) and TypeScript type-checking/build scripts that pass locally before deployment.
