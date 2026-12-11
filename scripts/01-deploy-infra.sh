#!/usr/bin/env bash
# ==============================================================================
# 01-deploy-infra.sh
# Human-executable full infrastructure & initial application deployment script.
#
# Governance:
#   - Uses AWS_PROFILE=kadhirvel-devops-admin (human operator only).
#   - AI agents must NEVER execute this script.
#
# What this script does:
#   1. Verifies AWS admin identity and required CLI tooling.
#   2. Initializes, validates, plans, and (after confirmation) applies Terraform.
#   3. Builds & pushes the graphql-fargate Docker image to ECR and stabilizes ECS.
#   4. Builds & deploys the AWS SAM Lambda stack (backend-lambda/).
#   5. Builds & deploys the React SPA (frontend/) to S3 + CloudFront.
#   6. Runs post-deploy verification checks & prints GitHub Actions configuration.
# ==============================================================================
set -euo pipefail

export AWS_PROFILE="kadhirvel-devops-admin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

# Helper to extract simple string values from infra/terraform.tfvars
read_tfvar() {
  local key="$1"
  local default_val="$2"
  if [[ -f "infra/terraform.tfvars" ]]; then
    local val
    val=$(grep -E "^[[:space:]]*${key}[[:space:]]*=" infra/terraform.tfvars | head -n1 | sed -E 's/^[^=]*=[[:space:]]*"?([^"#]*)"?.*$/\1/' | xargs || true)
    if [[ -n "${val}" ]]; then
      echo "${val}"
      return
    fi
  fi
  echo "${default_val}"
}

PROJECT_NAME="$(read_tfvar "project_name" "graphql-serverless")"
ENVIRONMENT="$(read_tfvar "environment" "dev")"
AWS_REGION="$(read_tfvar "aws_region" "ap-southeast-2")"
DB_NAME="$(read_tfvar "db_name" "itemsdb")"
SAM_STACK_NAME="${PROJECT_NAME}-backend-${ENVIRONMENT}"

export AWS_REGION
export AWS_DEFAULT_REGION="${AWS_REGION}"

echo "=================================================================="
echo " Step 0: Pre-Flight Checks (Profile: ${AWS_PROFILE}, Region: ${AWS_REGION})"
echo "=================================================================="

for cmd in aws terraform sam docker npm jq curl; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command '${cmd}' not found in PATH." >&2
    exit 1
  fi
done

if [[ ! -f "infra/terraform.tfvars" ]]; then
  echo "ERROR: infra/terraform.tfvars not found. Copy infra/terraform.tfvars.example first." >&2
  exit 1
fi

CALLER_JSON=$(aws sts get-caller-identity --output json)
CALLER_ARN=$(echo "${CALLER_JSON}" | jq -r '.Arn')
ACCOUNT_ID=$(echo "${CALLER_JSON}" | jq -r '.Account')
echo "Authenticated AWS Identity: ${CALLER_ARN} (Account: ${ACCOUNT_ID})"

if [[ "${CALLER_ARN}" == *"agy-auditor"* ]]; then
  echo "ERROR: Resolved identity is read-only 'agy-auditor'. Check AWS_PROFILE=${AWS_PROFILE}." >&2
  exit 1
fi

echo ""
echo "=================================================================="
echo " Step 1: Terraform Init, Validate & Plan (infra/)"
echo "=================================================================="
terraform -chdir=infra init -input=false
terraform -chdir=infra validate
terraform -chdir=infra plan -out=tfplan

echo ""
read -r -p "Review the Terraform plan above. Apply to AWS (${AWS_REGION}, ${ENVIRONMENT})? [y/N]: " CONFIRM
if [[ ! "${CONFIRM}" =~ ^[Yy]$ ]]; then
  echo "Aborted by operator. No AWS resources were modified."
  exit 0
fi

terraform -chdir=infra apply -input=false tfplan

echo ""
echo "=================================================================="
echo " Step 2: Capture Terraform Outputs"
echo "=================================================================="
ECR_URL=$(terraform -chdir=infra output -raw ecr_repository_url)
ECS_CLUSTER=$(terraform -chdir=infra output -raw ecs_cluster_name)
ECS_SERVICE=$(terraform -chdir=infra output -raw ecs_service_name)
ECS_TASK_FAMILY=$(terraform -chdir=infra output -raw ecs_task_definition_family)
PRIVATE_SUBNET_IDS=$(terraform -chdir=infra output -json private_app_subnet_ids | jq -r 'join(",")')
LAMBDA_SG_ID=$(terraform -chdir=infra output -raw lambda_security_group_id)
DB_SECRET_ARN=$(terraform -chdir=infra output -raw db_secret_arn)
DB_HOST=$(terraform -chdir=infra output -raw rds_endpoint)
FARGATE_GRAPHQL_URL=$(terraform -chdir=infra output -raw internal_alb_graphql_url)
FRONTEND_BUCKET=$(terraform -chdir=infra output -raw frontend_s3_bucket)
CF_DIST_ID=$(terraform -chdir=infra output -raw cloudfront_distribution_id 2>/dev/null || true)
CF_URL=$(terraform -chdir=infra output -raw cloudfront_url 2>/dev/null || true)
CF_DOMAIN="${CF_URL#https://}"
ALLOWED_ORIGIN="${CF_URL:-*}"
GITHUB_ROLE_ARN=$(terraform -chdir=infra output -raw github_actions_role_arn)
SNS_TOPIC_ARN=$(terraform -chdir=infra output -raw alerts_sns_topic_arn)

echo "ECR Repository : ${ECR_URL}"
echo "RDS Endpoint   : ${DB_HOST}"
echo "Internal ALB   : ${FARGATE_GRAPHQL_URL}"
echo "CloudFront URL : ${CF_URL}"
echo "GitHub Role ARN: ${GITHUB_ROLE_ARN}"

echo ""
echo "=================================================================="
echo " Step 3: Build & Push graphql-fargate Image to ECR & Stabilize ECS"
echo "=================================================================="
aws ecr get-login-password --region "${AWS_REGION}" \
  | docker login --username AWS --password-stdin "${ECR_URL}"

docker build -t "${ECR_URL}:latest" graphql-fargate/
docker push "${ECR_URL}:latest"

aws ecs update-service \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --service "${ECS_SERVICE}" \
  --force-new-deployment >/dev/null

echo "Waiting for ECS Fargate service (${ECS_SERVICE}) to stabilize..."
aws ecs wait services-stable \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --services "${ECS_SERVICE}"

RUNNING_COUNT=$(aws ecs describe-services \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --services "${ECS_SERVICE}" \
  --query 'services[0].runningCount' \
  --output text)
echo "VERIFIED: ECS Fargate running tasks = ${RUNNING_COUNT}"

echo ""
echo "=================================================================="
echo " Step 4: Build & Deploy AWS SAM Lambda Stack (${SAM_STACK_NAME})"
echo "=================================================================="
(
  cd backend-lambda
  npm ci
  export PATH="$PWD/node_modules/.bin:$PATH"
  sam build --template-file template.yaml
  sam deploy \
    --stack-name "${SAM_STACK_NAME}" \
    --region "${AWS_REGION}" \
    --resolve-s3 \
    --capabilities CAPABILITY_IAM \
    --no-confirm-changeset \
    --no-fail-on-empty-changeset \
    --on-failure ROLLBACK \
    --parameter-overrides \
      Environment="${ENVIRONMENT}" \
      PrivateSubnetIds="${PRIVATE_SUBNET_IDS}" \
      LambdaSecurityGroupId="${LAMBDA_SG_ID}" \
      DbSecretArn="${DB_SECRET_ARN}" \
      DbHost="${DB_HOST}" \
      DbPort="5432" \
      DbName="${DB_NAME}" \
      FargateGraphqlUrl="${FARGATE_GRAPHQL_URL}" \
      AllowedOrigin="${ALLOWED_ORIGIN}"
)

GRAPHQL_QUERY_URL=$(aws cloudformation describe-stacks \
  --region "${AWS_REGION}" \
  --stack-name "${SAM_STACK_NAME}" \
  --query "Stacks[0].Outputs[?OutputKey=='GraphqlQueryUrl'].OutputValue" \
  --output text)
GRAPHQL_MUTATION_URL=$(aws cloudformation describe-stacks \
  --region "${AWS_REGION}" \
  --stack-name "${SAM_STACK_NAME}" \
  --query "Stacks[0].Outputs[?OutputKey=='GraphqlMutationUrl'].OutputValue" \
  --output text)

echo "VERIFIED: SAM GraphqlQueryUrl    = ${GRAPHQL_QUERY_URL}"
echo "VERIFIED: SAM GraphqlMutationUrl = ${GRAPHQL_MUTATION_URL}"

echo ""
echo "=================================================================="
echo " Step 5: Build & Deploy React Frontend to S3 + CloudFront"
echo "=================================================================="
(
  cd frontend
  npm ci
  VITE_GRAPHQL_URL="${GRAPHQL_QUERY_URL}" \
  VITE_GRAPHQL_MUTATION_URL="${GRAPHQL_MUTATION_URL}" \
  npm run build
)

aws s3 sync frontend/dist "s3://${FRONTEND_BUCKET}" \
  --region "${AWS_REGION}" \
  --delete \
  --cache-control "public, max-age=31536000, immutable" \
  --exclude "index.html"

aws s3 cp frontend/dist/index.html "s3://${FRONTEND_BUCKET}/index.html" \
  --region "${AWS_REGION}" \
  --cache-control "no-cache, no-store, must-revalidate"

if [[ -n "${CF_DIST_ID}" ]]; then
  INVALIDATION_ID=$(aws cloudfront create-invalidation \
    --distribution-id "${CF_DIST_ID}" \
    --paths "/*" \
    --query 'Invalidation.Id' \
    --output text)
  echo "Waiting for CloudFront invalidation (${INVALIDATION_ID}) to complete..."
  aws cloudfront wait invalidation-completed \
    --distribution-id "${CF_DIST_ID}" \
    --id "${INVALIDATION_ID}"

  HTTP_STATUS=$(curl -sS -o /dev/null -w "%{http_code}" "${CF_URL}/")
  echo "VERIFIED: CloudFront ${CF_URL}/ returned HTTP ${HTTP_STATUS}"
  if [[ "${HTTP_STATUS}" != "200" ]]; then
    echo "WARNING: Expected HTTP 200 from CloudFront, got ${HTTP_STATUS}." >&2
  fi
else
  echo "NOTE: CloudFront distribution is disabled/pending AWS Support verification; skipping invalidation."
  aws s3api head-object \
    --region "${AWS_REGION}" \
    --bucket "${FRONTEND_BUCKET}" \
    --key "index.html" >/dev/null
  echo "VERIFIED: s3://${FRONTEND_BUCKET}/index.html uploaded."
fi

echo ""
echo "=================================================================="
echo " GitHub Actions Secrets & Variables Checklist"
echo "=================================================================="
echo "Add these in GitHub -> Settings -> Secrets and variables -> Actions:"
echo ""
echo "[Repository Secrets]"
echo "  AWS_ROLE_ARN              = ${GITHUB_ROLE_ARN}"
echo "  DB_SECRET_ARN             = ${DB_SECRET_ARN}"
echo ""
echo "[Repository Variables]"
echo "  AWS_REGION                = ${AWS_REGION}"
echo "  ENVIRONMENT               = ${ENVIRONMENT}"
echo "  SAM_STACK_NAME            = ${SAM_STACK_NAME}"
echo "  ECR_REPOSITORY_URL        = ${ECR_URL}"
echo "  ECS_CLUSTER_NAME          = ${ECS_CLUSTER}"
echo "  ECS_SERVICE_NAME          = ${ECS_SERVICE}"
echo "  ECS_TASK_DEFINITION_FAMILY= ${ECS_TASK_FAMILY}"
echo "  PRIVATE_SUBNET_IDS        = ${PRIVATE_SUBNET_IDS}"
echo "  LAMBDA_SECURITY_GROUP_ID  = ${LAMBDA_SG_ID}"
echo "  DB_HOST                   = ${DB_HOST}"
echo "  DB_PORT                   = 5432"
echo "  DB_NAME                   = ${DB_NAME}"
echo "  FARGATE_GRAPHQL_URL       = ${FARGATE_GRAPHQL_URL}"
echo "  ALLOWED_ORIGIN            = ${ALLOWED_ORIGIN}"
echo "  FRONTEND_S3_BUCKET        = ${FRONTEND_BUCKET}"
echo "  CLOUDFRONT_DISTRIBUTION_ID= ${CF_DIST_ID}"
echo "  CLOUDFRONT_DOMAIN         = ${CF_DOMAIN}"
echo "  VITE_GRAPHQL_URL          = ${GRAPHQL_QUERY_URL}"
echo "  VITE_GRAPHQL_MUTATION_URL = ${GRAPHQL_MUTATION_URL}"
echo ""
echo "SNS Alerts Topic ARN: ${SNS_TOPIC_ARN}"
echo "(Check your alert_email inbox to confirm the SNS subscription!)"
echo ""
echo "NOTE: Lambda functions run on Node.js 22 (nodejs22.x) and graphql-fargate uses node:22-alpine."
echo ""
echo "NEXT STEP: Run ./scripts/02-init-db.sh to initialize RDS PostgreSQL and run GraphQL smoke tests."
