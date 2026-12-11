# GraphQL-Based Serverless Architecture with RDS Integration

Production-ready reference implementation of a hybrid serverless and containerized GraphQL architecture on AWS, backed by Amazon RDS PostgreSQL and automated with Terraform, AWS SAM, Docker, and GitHub Actions.

---

## Architecture Overview

See [docs/architecture.mmd](docs/architecture.mmd) (Mermaid) and [docs/architecture.drawio](docs/architecture.drawio) (Draw.io) for the end-to-end architecture diagram.

### Request & Data Flow
1. **Frontend Edge (`frontend/`)**: React + Vite + TypeScript SPA hosted in a private Amazon S3 bucket behind Amazon CloudFront with Origin Access Control (OAC) and HTTPS enforcement.
2. **Serverless GraphQL Layer (`backend-lambda/`)**: Amazon API Gateway routes GraphQL requests to Node.js 22 AWS Lambda functions (`queryHandler`, `mutationHandler`) running Apollo Server inside private VPC subnets:
   - Simple queries (`items`, `item`) and mutations (`createItem`, `updateItemStatus`, `deleteItem`) connect directly to RDS PostgreSQL using cached credentials from AWS Secrets Manager.
   - Complex operations (`itemStats`, `searchItems`, `bulkUpdateStatus`, or selection depth > 3) are forwarded over the private VPC to the internal ALB fronting ECS Fargate.
   - Mutations publish item change events to an SNS topic (`ItemEventsTopic`), triggering `subscriptionNotifier`.
3. **Private Compute Layer (`graphql-fargate/`)**: Multi-stage Alpine container running Apollo Server + Express on ECS Fargate in private subnets with `/health` target group checks and Application Auto Scaling.
4. **Data Layer (`database/`)**: Amazon RDS PostgreSQL 16 (`db.t4g.micro`) in isolated private database subnets with KMS encryption at rest, automated backups, storage autoscaling, and an optional read replica.

---

## Repository Structure

```text
.
├── AGENTS.md                         # Project security, IaC, and coding conventions
├── README.md                         # Architecture, deployment, and operations guide
├── database/
│   ├── schema.sql                    # PostgreSQL schema (items table, indexes, trigger)
│   └── seed.sql                      # Idempotent seed data
├── frontend/                         # React + Vite + TypeScript client + Vitest tests
├── backend-lambda/                   # Node.js 22 Lambda handlers + AWS SAM template.yaml
├── graphql-fargate/                  # Node.js 22 Apollo Server + Dockerfile + compose
├── infra/                            # Terraform IaC (VPC, SGs, RDS, ECS, S3/CF, IAM, CW)
├── docs/
│   ├── architecture.mmd              # Mermaid architecture diagram
│   └── architecture.drawio           # Draw.io architecture diagram
└── .github/workflows/
    ├── frontend-ci-cd.yml            # Frontend lint/test/build + S3 sync + CloudFront invalidation
    └── backend-ci-cd.yml             # Backend test/build + ECR/ECS + SAM deploy + smoke/rollback
```

---

## Prerequisites

- **Local Development & Validation**:
  - Node.js `>= 22.x` and npm
  - Docker & Docker Compose
  - Terraform `>= 1.6.0`
- **AWS Deployment**:
  - AWS CLI v2 & AWS SAM CLI
  - An AWS account with permissions to provision VPC, RDS, ECS, ECR, S3, CloudFront, Lambda, Secrets Manager, CloudWatch, and IAM resources

---

## Local Verification & Testing

### 1. Run Unit Tests & Typechecks Across All Packages
```bash
# Private GraphQL Fargate service
cd graphql-fargate && npm ci && npm run typecheck && npm test && npm run build

# AWS Lambda handlers
cd ../backend-lambda && npm ci && npm run typecheck && npm test && npm run build

# React Vite frontend
cd ../frontend && npm ci && npm run typecheck && npm test && npm run build
```

### 2. Run Local PostgreSQL + `graphql-fargate` via Docker Compose
```bash
cd graphql-fargate
docker compose up --build
```
- PostgreSQL initializes automatically using `database/schema.sql` and `database/seed.sql`.
- Health check endpoint: `http://localhost:4000/health`
- GraphQL endpoint: `http://localhost:4000/graphql`

### 3. Run Frontend Locally
```bash
cd frontend
cp .env.example .env
npm run dev
```

---

## Step-by-Step AWS Deployment

### Step 1: Provision Core Infrastructure with Terraform (`infra/`)
```bash
cd infra
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars (e.g., github_repo, alert_email, environment)

terraform init
terraform validate
terraform plan -out=tfplan
terraform apply tfplan
```
Save the Terraform outputs (`private_app_subnet_ids`, `lambda_security_group_id`, `db_secret_arn`, `rds_endpoint`, `internal_alb_graphql_url`, `ecr_repository_url`, `frontend_s3_bucket`, `cloudfront_distribution_id`, `github_actions_role_arn`).

### Step 2: Build & Push `graphql-fargate` Container to ECR
```bash
ECR_URL=$(terraform -chdir=infra output -raw ecr_repository_url)
aws ecr get-login-password --region ap-southeast-2 | docker login --username AWS --password-stdin "$ECR_URL"

cd graphql-fargate
docker build -t "${ECR_URL}:latest" .
docker push "${ECR_URL}:latest"

aws ecs update-service \
  --cluster "$(terraform -chdir=../infra output -raw ecs_cluster_name)" \
  --service "$(terraform -chdir=../infra output -raw ecs_service_name)" \
  --force-new-deployment
```

### Step 3: Initialize Database Schema & Seed Data
From a bastion host, AWS Systems Manager Session Manager port-forward, or VPC-connected runner:
```bash
psql "host=<RDS_ENDPOINT> port=5432 dbname=itemsdb user=postgres sslmode=require" -f database/schema.sql
psql "host=<RDS_ENDPOINT> port=5432 dbname=itemsdb user=postgres sslmode=require" -f database/seed.sql
```

### Step 4: Deploy Serverless Functions with AWS SAM (`backend-lambda/`)
```bash
cd backend-lambda
sam build --template-file template.yaml
sam deploy \
  --stack-name graphql-serverless-backend-dev \
  --resolve-s3 \
  --capabilities CAPABILITY_IAM \
  --parameter-overrides \
    Environment=dev \
    PrivateSubnetIds="<subnet-a>,<subnet-b>" \
    LambdaSecurityGroupId="<lambda-sg-id>" \
    DbSecretArn="<db-secret-arn>" \
    DbHost="<rds-endpoint>" \
    FargateGraphqlUrl="http://<internal-alb-dns>/graphql"
```

### Step 5: Deploy Frontend to S3 + CloudFront (`frontend/`)
```bash
cd frontend
VITE_GRAPHQL_URL="<SAM_GraphqlQueryUrl>" \
VITE_GRAPHQL_MUTATION_URL="<SAM_GraphqlMutationUrl>" \
npm run build

aws s3 sync dist "s3://<FRONTEND_S3_BUCKET>" --delete
aws cloudfront create-invalidation --distribution-id "<CLOUDFRONT_DIST_ID>" --paths "/*"
```

### Step 6: Configure GitHub Actions CI/CD (OIDC)
Set the following in GitHub Repository **Settings → Secrets and variables → Actions**:
- **Secret**: `AWS_ROLE_ARN` (Terraform output `github_actions_role_arn`), `DB_SECRET_ARN`
- **Variables**: `AWS_REGION`, `ENVIRONMENT`, `FRONTEND_S3_BUCKET`, `CLOUDFRONT_DISTRIBUTION_ID`, `CLOUDFRONT_DOMAIN`, `VITE_GRAPHQL_URL`, `VITE_GRAPHQL_MUTATION_URL`, `ECR_REPOSITORY_URL`, `ECS_CLUSTER_NAME`, `ECS_SERVICE_NAME`, `ECS_TASK_DEFINITION_FAMILY`, `PRIVATE_SUBNET_IDS`, `LAMBDA_SECURITY_GROUP_ID`, `DB_HOST`, `FARGATE_GRAPHQL_URL`, `SAM_STACK_NAME`

---

## Security & IAM Hardening

- **No Static Credentials**: GitHub Actions authenticates to AWS exclusively via short-lived OIDC tokens (`sts:AssumeRoleWithWebIdentity`) restricted to the configured `github_repo`.
- **Private Network Isolation**: RDS PostgreSQL, ECS Fargate tasks, the internal ALB, and Lambda ENIs reside in private subnets (`assign_public_ip = false` / `publicly_accessible = false`).
- **Strict Security Group Chaining**:
  `CloudFront/Internet -> API Gateway -> Lambda SG -> Internal ALB SG (80) -> ECS Fargate SG (4000) -> RDS SG (5432)`
- **Private S3 + CloudFront OAC**: S3 `PublicAccessBlock` disables all public access; only CloudFront (`AWS:SourceArn`) can read objects via SigV4 OAC.
- **Secrets Management**: RDS credentials and internal API keys live in AWS Secrets Manager (`infra/secrets_iam.tf`), cached in memory across warm Lambda invocations and injected via ECS container `secrets` without appearing in source code or Docker images.
- **Non-Root Container**: `graphql-fargate/Dockerfile` builds on `node:22-alpine` and runs under non-root `appuser`.

---

## Database Setup & Scaling

- **Engine & Sizing**: RDS PostgreSQL 16 on `db.t4g.micro` (`gp3`) encrypted with a rotation-enabled customer-managed KMS key.
- **Backups & High Availability**: 1-day automated backup retention by default (`db_backup_retention_period = 1` for AWS Free Plan compatibility; configurable up to 35 days), CloudWatch PostgreSQL log exports (`postgresql`, `upgrade`), `multi_az = true` and `deletion_protection = true` in `prod`.

> **AWS Free Plan & Account Constraints (`908244053072`)**: Account `908244053072` is restricted by AWS Organizations SCP `p-jz2s11ll` to `ap-southeast-2`, requires `backup_retention_period = 1` on RDS, and requires AWS Support account verification before `aws_cloudfront_distribution` can be created.
- **Scaling**: Storage autoscaling (`20 GiB` → `100 GiB`) is enabled by default, and `enable_read_replica = true` provisions an encrypted private read replica.

---

## CloudWatch Monitoring, Auto Scaling & Rollback Strategy

### Observability & Alarms (`infra/monitoring.tf` & `backend-lambda/template.yaml`)
- **Log Groups**: 14-day retention for ECS Fargate and all three Lambda functions.
- **Custom Metrics**: `aws_cloudwatch_log_metric_filter` extracts structured `"level":"error"` events from `graphql-fargate` into the custom `GraphQLServerErrors` metric.
- **Alarms → SNS**: Monitors Lambda `Errors` and `p95 Duration`, ECS `CPUUtilization` / `MemoryUtilization`, internal ALB `UnHealthyHostCount`, and RDS `CPUUtilization` / `DatabaseConnections`, routing notifications to the SNS ops alert topic.

### Auto Scaling
- ECS Fargate uses Application Auto Scaling target-tracking policies maintaining 70% average CPU and 75% average memory utilization (`min=1`, `max=4` tasks).

### Automated Rollback Strategy
1. **Lambda Canary Rollback (AWS SAM)**: `QueryHandlerFunction` and `MutationHandlerFunction` deploy with `Canary10Percent5Minutes` and `DeploymentPreference.Alarms` bound to CloudWatch error and p95 duration alarms; CodeDeploy automatically shifts traffic back if an alarm trips.
2. **ECS Deployment Circuit Breaker**: `aws_ecs_service` enables `deployment_circuit_breaker { enable = true, rollback = true }`, automatically reverting failed container rollouts that fail `/health` checks.
3. **CI/CD Post-Deploy Verification & Rollback**: `.github/workflows/backend-ci-cd.yml` runs live GraphQL smoke tests (direct RDS query + Fargate-forwarded `itemStats` query) and automatically rolls back both ECS (`prev_task_def`) and CloudFormation/SAM (`rollback-stack` / `sam delete`) on any failure.
