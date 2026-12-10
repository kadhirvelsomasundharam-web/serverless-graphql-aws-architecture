#!/usr/bin/env bash
# ==============================================================================
# 03-destroy-all.sh
# Human-executable full teardown script for AWS SAM, S3, ECR, and Terraform.
#
# Governance:
#   - Uses AWS_PROFILE=kadhirvel-devops-admin (human operator only).
#   - AI agents must NEVER execute this script.
#
# What this script does:
#   1. Prompts for explicit confirmation ('DESTROY').
#   2. Deletes the AWS SAM CloudFormation stack (releasing Lambda VPC ENIs).
#   3. Empties all versions/delete markers from the private frontend S3 bucket.
#   4. Deletes all images from the ECR repository.
#   5. Runs terraform destroy in infra/ and removes local tfplan.
#   6. Verifies all target resources are removed.
# ==============================================================================
set -euo pipefail

export AWS_PROFILE="kadhirvel-devops-admin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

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
SAM_STACK_NAME="${PROJECT_NAME}-backend-${ENVIRONMENT}"
ECR_REPO_NAME="${PROJECT_NAME}-${ENVIRONMENT}-graphql-fargate"

export AWS_REGION
export AWS_DEFAULT_REGION="${AWS_REGION}"

echo "=================================================================="
echo " Step 0: Pre-Flight Checks (Profile: ${AWS_PROFILE}, Region: ${AWS_REGION})"
echo "=================================================================="

for cmd in aws terraform sam jq; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command '${cmd}' not found in PATH." >&2
    exit 1
  fi
done

CALLER_JSON=$(aws sts get-caller-identity --output json)
CALLER_ARN=$(echo "${CALLER_JSON}" | jq -r '.Arn')
ACCOUNT_ID=$(echo "${CALLER_JSON}" | jq -r '.Account')
echo "Authenticated AWS Identity: ${CALLER_ARN} (Account: ${ACCOUNT_ID})"

if [[ "${CALLER_ARN}" == *"agy-auditor"* ]]; then
  echo "ERROR: Resolved identity is read-only 'agy-auditor'. Check AWS_PROFILE=${AWS_PROFILE}." >&2
  exit 1
fi

FRONTEND_BUCKET=$(terraform -chdir=infra output -raw frontend_s3_bucket 2>/dev/null || echo "${PROJECT_NAME}-${ENVIRONMENT}-frontend-${ACCOUNT_ID}")

echo ""
echo "WARNING: This will PERMANENTLY DESTROY:"
echo "  - SAM Stack     : ${SAM_STACK_NAME} (API Gateway, Lambdas, SNS, Alarms)"
echo "  - S3 Bucket     : ${FRONTEND_BUCKET} (and all object versions)"
echo "  - ECR Repository: ${ECR_REPO_NAME} (and all container images)"
echo "  - Terraform IaC : VPC, NAT Gateway, Internal ALB, ECS Fargate, RDS PostgreSQL, CloudFront, IAM OIDC"
echo ""
read -r -p "Type 'DESTROY' to proceed: " CONFIRM
if [[ "${CONFIRM}" != "DESTROY" ]]; then
  echo "Aborted by operator. Nothing was deleted."
  exit 0
fi

echo ""
echo "=================================================================="
echo " Step 1: Delete AWS SAM Stack (${SAM_STACK_NAME})"
echo "=================================================================="
if aws cloudformation describe-stacks --region "${AWS_REGION}" --stack-name "${SAM_STACK_NAME}" >/dev/null 2>&1; then
  sam delete --stack-name "${SAM_STACK_NAME}" --region "${AWS_REGION}" --no-prompts
  echo "VERIFIED: SAM stack '${SAM_STACK_NAME}' deleted."
else
  echo "SAM stack '${SAM_STACK_NAME}' not found; skipping."
fi

echo ""
echo "=================================================================="
echo " Step 2: Empty Versioned Frontend S3 Bucket (${FRONTEND_BUCKET})"
echo "=================================================================="
if aws s3api head-bucket --bucket "${FRONTEND_BUCKET}" --region "${AWS_REGION}" >/dev/null 2>&1; then
  while true; do
    DELETE_PAYLOAD=$(aws s3api list-object-versions \
      --bucket "${FRONTEND_BUCKET}" \
      --region "${AWS_REGION}" \
      --max-items 1000 \
      --output json | jq -c '{
        Objects: ([(.Versions // [])[], (.DeleteMarkers // [])[]] | map({Key: .Key, VersionId: .VersionId})),
        Quiet: true
      }')

    COUNT=$(echo "${DELETE_PAYLOAD}" | jq '.Objects | length')
    if [[ "${COUNT}" -eq 0 ]]; then
      break
    fi

    echo "Deleting ${COUNT} object versions/markers from s3://${FRONTEND_BUCKET}..."
    aws s3api delete-objects \
      --bucket "${FRONTEND_BUCKET}" \
      --region "${AWS_REGION}" \
      --delete "${DELETE_PAYLOAD}" >/dev/null
  done
  echo "VERIFIED: S3 bucket '${FRONTEND_BUCKET}' is empty."
else
  echo "S3 bucket '${FRONTEND_BUCKET}' not found; skipping."
fi

echo ""
echo "=================================================================="
echo " Step 3: Delete Images in ECR Repository (${ECR_REPO_NAME})"
echo "=================================================================="
if aws ecr describe-repositories --repository-names "${ECR_REPO_NAME}" --region "${AWS_REGION}" >/dev/null 2>&1; then
  IMAGE_IDS=$(aws ecr list-images \
    --repository-name "${ECR_REPO_NAME}" \
    --region "${AWS_REGION}" \
    --query 'imageIds' \
    --output json)

  if [[ "${IMAGE_IDS}" != "[]" && -n "${IMAGE_IDS}" ]]; then
    echo "Deleting container images from ECR repository '${ECR_REPO_NAME}'..."
    aws ecr batch-delete-image \
      --repository-name "${ECR_REPO_NAME}" \
      --region "${AWS_REGION}" \
      --image-ids "${IMAGE_IDS}" >/dev/null
  fi
  echo "VERIFIED: ECR repository '${ECR_REPO_NAME}' has no remaining images."
else
  echo "ECR repository '${ECR_REPO_NAME}' not found; skipping."
fi

echo ""
echo "=================================================================="
echo " Step 4: Terraform Destroy (infra/)"
echo "=================================================================="
terraform -chdir=infra destroy -auto-approve
rm -f infra/tfplan

echo ""
echo "=================================================================="
echo " Step 5: Post-Destroy Verification"
echo "=================================================================="
if aws cloudformation describe-stacks --region "${AWS_REGION}" --stack-name "${SAM_STACK_NAME}" >/dev/null 2>&1; then
  echo "WARNING: SAM stack '${SAM_STACK_NAME}' still exists." >&2
else
  echo "VERIFIED: SAM stack '${SAM_STACK_NAME}' removed."
fi

if aws s3api head-bucket --bucket "${FRONTEND_BUCKET}" --region "${AWS_REGION}" >/dev/null 2>&1; then
  echo "WARNING: S3 bucket '${FRONTEND_BUCKET}' still exists." >&2
else
  echo "VERIFIED: S3 bucket '${FRONTEND_BUCKET}' removed."
fi

if aws ecr describe-repositories --repository-names "${ECR_REPO_NAME}" --region "${AWS_REGION}" >/dev/null 2>&1; then
  echo "WARNING: ECR repository '${ECR_REPO_NAME}' still exists." >&2
else
  echo "VERIFIED: ECR repository '${ECR_REPO_NAME}' removed."
fi

echo ""
echo "NOTE: Secrets Manager secret '${PROJECT_NAME}-${ENVIRONMENT}/rds-credentials' and the"
echo "RDS KMS key are scheduled for deletion with a 7-day recovery window per Terraform config."
echo "If you re-deploy immediately with the same project_name/environment, force-delete the secret first:"
echo "  AWS_PROFILE=${AWS_PROFILE} aws secretsmanager delete-secret --secret-id ${PROJECT_NAME}-${ENVIRONMENT}/rds-credentials --force-delete-without-recovery --region ${AWS_REGION}"
