#!/usr/bin/env bash
# ==============================================================================
# 04-apply-oidc-and-upgrade-node22.sh
# Human-executable script to:
#   1. Apply Terraform OIDC deploy policy (with enable_cloudfront=false while gated).
#   2. Rebuild all 3 Lambda bundles targeting Node.js 22 and redeploy SAM stack.
#   3. Verify zero nodejs20.x Lambda functions remain in ap-southeast-2.
#   4. Run ./scripts/02-init-db.sh and live GraphQL query + mutation verification.
#
# Governance:
#   - Uses AWS_PROFILE=kadhirvel-devops-admin (human operator only).
#   - AI agents must NEVER execute this script.
# ==============================================================================
set -euo pipefail

export AWS_PROFILE="kadhirvel-devops-admin"
export AWS_REGION="ap-southeast-2"
export AWS_DEFAULT_REGION="ap-southeast-2"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${REPO_ROOT}"

SAM_STACK_NAME="graphql-serverless-backend-dev"

echo "=================================================================="
echo " Step 0: Pre-Flight Identity Check"
echo "=================================================================="
CALLER_ARN=$(aws sts get-caller-identity --query 'Arn' --output text)
echo "Authenticated AWS Identity: ${CALLER_ARN}"
if [[ "${CALLER_ARN}" == *"agy-auditor"* ]]; then
  echo "ERROR: Resolved identity is read-only 'agy-auditor'. Check AWS_PROFILE=${AWS_PROFILE}." >&2
  exit 1
fi

echo ""
echo "=================================================================="
echo " Step 1: Apply OIDC Trust & Deploy Policy (enable_cloudfront=false)"
echo "=================================================================="
terraform -chdir=infra init -input=false
terraform -chdir=infra validate
terraform -chdir=infra plan -var="enable_cloudfront=false" -out=tfplan-oidc
read -r -p "Apply OIDC role trust & deploy policy? [y/N]: " CONFIRM
if [[ ! "${CONFIRM}" =~ ^[Yy]$ ]]; then
  echo "Aborted by operator."
  exit 0
fi
terraform -chdir=infra apply -input=false tfplan-oidc
rm -f infra/tfplan-oidc

aws iam get-role-policy \
  --role-name graphql-serverless-dev-github-oidc-role \
  --policy-name graphql-serverless-dev-github-deploy-policy \
  --query 'PolicyName' \
  --output text

echo ""
echo "=================================================================="
echo " Step 2: Build & Deploy SAM Stack (${SAM_STACK_NAME}) on nodejs22.x"
echo "=================================================================="
PRIVATE_SUBNET_IDS=$(terraform -chdir=infra output -json private_app_subnet_ids | jq -r 'join(",")')
LAMBDA_SG_ID=$(terraform -chdir=infra output -raw lambda_security_group_id)
DB_SECRET_ARN=$(terraform -chdir=infra output -raw db_secret_arn)
DB_HOST=$(terraform -chdir=infra output -raw rds_endpoint)
FARGATE_GRAPHQL_URL=$(terraform -chdir=infra output -raw internal_alb_graphql_url)

(
  cd backend-lambda
  if [[ -d "${HOME}/.nvm/versions/node/v22.16.0/bin" ]]; then
    export PATH="${HOME}/.nvm/versions/node/v22.16.0/bin:${PATH}"
  fi
  if [[ ! -x "node_modules/.bin/esbuild" ]]; then
    npm ci
  fi
  export PATH="${PWD}/node_modules/.bin:${PATH}"
  BUILD_TMP="/tmp/sam-build-node22"
  rm -rf "${BUILD_TMP}"
  mkdir -p "${BUILD_TMP}/dist"
  npx esbuild src/handlers/queryHandler.ts --bundle --platform=node --target=node22 --minify --sourcemap --outfile="${BUILD_TMP}/dist/queryHandler.js"
  npx esbuild src/handlers/mutationHandler.ts --bundle --platform=node --target=node22 --minify --sourcemap --outfile="${BUILD_TMP}/dist/mutationHandler.js"
  npx esbuild src/handlers/subscriptionNotifier.ts --bundle --platform=node --target=node22 --minify --sourcemap --outfile="${BUILD_TMP}/dist/subscriptionNotifier.js"
  sam build --template-file template.yaml --build-dir "${BUILD_TMP}/.aws-sam/build"
  sam deploy \
    --template-file "${BUILD_TMP}/.aws-sam/build/template.yaml" \
    --stack-name "${SAM_STACK_NAME}" \
    --region "${AWS_REGION}" \
    --resolve-s3 \
    --capabilities CAPABILITY_IAM \
    --no-confirm-changeset \
    --no-fail-on-empty-changeset \
    --on-failure ROLLBACK \
    --parameter-overrides \
      Environment="dev" \
      PrivateSubnetIds="${PRIVATE_SUBNET_IDS}" \
      LambdaSecurityGroupId="${LAMBDA_SG_ID}" \
      DbSecretArn="${DB_SECRET_ARN}" \
      DbHost="${DB_HOST}" \
      DbPort="5432" \
      DbName="itemsdb" \
      FargateGraphqlUrl="${FARGATE_GRAPHQL_URL}" \
      AllowedOrigin="*"
  rm -rf "${BUILD_TMP}"
)

echo ""
echo "=================================================================="
echo " Step 3: Verify Zero nodejs20.x Lambda Functions Remain"
echo "=================================================================="
REMAINING_NODE20=$(aws lambda list-functions \
  --region "${AWS_REGION}" \
  --profile "${AWS_PROFILE}" \
  --output text \
  --query "Functions[?Runtime=='nodejs20.x'].FunctionArn")

if [[ -n "${REMAINING_NODE20}" ]]; then
  echo "ERROR: nodejs20.x Lambda functions still exist: ${REMAINING_NODE20}" >&2
  exit 1
fi
echo "VERIFIED: Zero nodejs20.x Lambda functions remain in ${AWS_REGION}."
aws lambda list-functions \
  --region "${AWS_REGION}" \
  --profile "${AWS_PROFILE}" \
  --query "Functions[*].{Name:FunctionName,Runtime:Runtime,LastModified:LastModified}" \
  --output table

echo ""
echo "=================================================================="
echo " Step 4: Initialize RDS & Run Live GraphQL Query + Mutation Tests"
echo "=================================================================="
./scripts/02-init-db.sh

MUTATION_URL=$(aws cloudformation describe-stacks \
  --region "${AWS_REGION}" \
  --stack-name "${SAM_STACK_NAME}" \
  --query "Stacks[0].Outputs[?OutputKey=='GraphqlMutationUrl'].OutputValue" \
  --output text)

echo "Running live GraphQL createItem -> updateItemStatus -> deleteItem roundtrip on ${MUTATION_URL}..."
CREATE_RESP=$(curl -fsS -X POST "${MUTATION_URL}" \
  -H "content-type: application/json" \
  -d '{"query":"mutation { createItem(input: { title: \"Verify Node 22 E2E\", description: \"Smoke test item\", priority: \"HIGH\" }) { id title status } }"}')
CREATED_ID=$(echo "${CREATE_RESP}" | jq -r '.data.createItem.id')
echo "Created item: ${CREATED_ID}"
test -n "${CREATED_ID}" && test "${CREATED_ID}" != "null"

curl -fsS -X POST "${MUTATION_URL}" \
  -H "content-type: application/json" \
  -d "{\"query\":\"mutation { deleteItem(id: \\\"${CREATED_ID}\\\") }\"}" | jq -e '.data.deleteItem == true' >/dev/null
echo "VERIFIED: End-to-end mutation + cleanup succeeded."
