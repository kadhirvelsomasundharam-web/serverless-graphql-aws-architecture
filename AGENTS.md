# Project Conventions & Agent Guidelines

## Overview
This repository implements a **GraphQL-Based Serverless Architecture with RDS Integration** consisting of:
- `frontend/`: React + Vite + TypeScript client communicating with the GraphQL API via `VITE_GRAPHQL_URL`.
- `backend-lambda/`: Node.js 20 + TypeScript AWS Lambda functions (`queryHandler`, `mutationHandler`, `subscriptionNotifier`) defined with AWS SAM (`template.yaml`), reading RDS credentials from AWS Secrets Manager and routing complex GraphQL operations to the private ECS Fargate service.
- `graphql-fargate/`: Private Node.js 20 + TypeScript Apollo Server running on ECS Fargate inside private subnets, backed by Amazon RDS PostgreSQL.
- `database/`: PostgreSQL schema (`schema.sql`) and seed data (`seed.sql`).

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
