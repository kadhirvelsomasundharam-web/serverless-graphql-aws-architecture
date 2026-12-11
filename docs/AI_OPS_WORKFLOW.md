# AI Operations & Dual-Profile AWS Workflow

This document defines the strict separation of duties between **AI agents** (read-only auditing, code authoring, and script generation) and the **human operator** (authenticated infrastructure execution and secret handling).

---

## 1. Dual-Profile AWS Architecture

| Attribute | Default Profile (`agy-auditor`) | Execution Profile (`kadhirvel-devops-admin`) |
| --- | --- | --- |
| **Operator** | AI Agents & automated read-only checks | Human operator only |
| **Usage** | Default AWS CLI profile (no `AWS_PROFILE` override) | Explicit `AWS_PROFILE=kadhirvel-devops-admin` |
| **Managed Policies** | `ReadOnlyAccess`, `SecurityAudit` | `AdministratorAccess` |
| **Explicit Denies** | `DenySecretPayloads` inline policy on `*`:<br>- `secretsmanager:GetSecretValue`<br>- `secretsmanager:GetRandomPassword`<br>- `ssm:GetParameter`, `ssm:GetParameters`, `ssm:GetParametersByPath`<br>- `kms:Decrypt` | None (full admin access for deployment & teardown) |
| **Allowed Actions** | Inspect non-secret metadata, validate configs, run local tests | `terraform apply/destroy`, `sam deploy/delete`, ECR push, DB init, S3/CF deploy |

---

## 2. Rules for All AI Agents

1. **Read-Only Default Profile Only**: AI agents must inspect AWS exclusively through the default CLI profile (`agy-auditor`).
2. **Never Use Admin Profile**: AI agents must **never** request credentials for, pass, or execute commands using `AWS_PROFILE=kadhirvel-devops-admin`.
3. **Never Run Mutating Infrastructure Commands**: AI agents must **never** execute mutating `aws`, `terraform apply`, `terraform destroy`, `sam deploy`, or `sam delete` commands directly.
4. **Human-Executable Scripts**: Whenever AWS provisioning, database initialization, deployment, or teardown is needed, AI agents must write clear, idempotent, step-by-step shell scripts under `scripts/` containing `AWS_PROFILE=kadhirvel-devops-admin`, pre-flight identity checks, interactive confirmations on destructive/apply actions, and post-step verification checks.
5. **Secret Isolation**: Never read, print, log, or embed plaintext RDS passwords, API keys, or AWS credentials in source code, scripts, or terminal outputs.

---

## 3. Pre-Flight Verification (AI Safe)

Run these read-only commands under the default profile to confirm governance controls before working:

```bash
# 1. Confirm default identity is agy-auditor
aws sts get-caller-identity

# 2. Confirm secret/parameter reads are explicitly denied
aws secretsmanager get-secret-value --secret-id preflight-deny-check
aws ssm get-parameter --name /preflight-deny-check

# 3. Validate local Terraform configuration without mutating state
terraform -chdir=infra validate
```

---

## 4. Human Execution Workflow

Review each script before executing it in your terminal:

1. **Deploy Infrastructure & Applications**:
   ```bash
   ./scripts/01-deploy-infra.sh
   ```
   - Verifies `AWS_PROFILE=kadhirvel-devops-admin`.
   - Runs `terraform init`, `validate`, `plan`, prompts for confirmation, and runs `terraform apply`.
   - Builds and pushes `graphql-fargate` (`node:22-alpine`) to ECR and waits for ECS Fargate stability.
   - Builds and deploys the AWS SAM Lambda stack (`backend-lambda/`, `nodejs22.x` runtime).
   - Builds and syncs the React SPA (`frontend/`) to S3 and invalidates CloudFront (when `enable_cloudfront = true`).
   - Prints all GitHub Actions Secrets & Variables required for CI/CD.

2. **Initialize Private RDS Database & Run Smoke Tests**:
   ```bash
   ./scripts/02-init-db.sh
   ```
   - Runs a one-off ECS Fargate task in the private VPC subnets using the container's Secrets Manager-injected `PGPASSWORD` (no password ever touches your local terminal).
   - Applies `database/schema.sql` and `database/seed.sql`.
   - Verifies row counts from CloudWatch Logs and executes live GraphQL smoke tests against API Gateway (`items` direct-RDS query and `itemStats` ECS Fargate query).

3. **Configure GitHub Actions OIDC CI/CD**:
   - Add the secrets and variables printed by `scripts/01-deploy-infra.sh` under **GitHub Repository -> Settings -> Secrets and variables -> Actions**.
   - Future pushes to `main` deploy automatically via GitHub OIDC (`github_actions_role_arn`) without static IAM keys.

4. **Tear Down All AWS Resources**:
   ```bash
   ./scripts/03-destroy-all.sh
   ```
   - Prompts for explicit confirmation.
   - Deletes the AWS SAM CloudFormation stack (releasing Lambda VPC ENIs).
   - Empties all versions/objects from the private frontend S3 bucket and deletes all ECR images.
   - Runs `terraform -chdir=infra destroy` and verifies resource cleanup.

---

## 5. AWS Free Plan & Account Constraints (`908244053072`)

- **Region Restriction**: AWS Organizations SCP `p-jz2s11ll` restricts account `908244053072` to `ap-southeast-2` (Sydney).
- **RDS Backup Retention**: Free Plan limits `aws_db_instance.primary` to `backup_retention_period = 1` (`db_backup_retention_period` in `infra/variables.tf`).
- **CloudFront Verification Gate**: `aws_cloudfront_distribution.frontend` requires AWS Support account verification approval before creation; until approved, deploy RDS, Secrets Manager, and ECS Fargate via targeted `terraform apply` before completing the full apply.
