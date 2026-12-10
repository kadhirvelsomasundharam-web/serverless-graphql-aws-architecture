#!/usr/bin/env bash
# ==============================================================================
# 02-init-db.sh
# Human-executable private RDS PostgreSQL schema & seed initialization script.
#
# Governance:
#   - Uses AWS_PROFILE=kadhirvel-devops-admin (human operator only).
#   - AI agents must NEVER execute this script.
#
# How it works (Zero public DB exposure, zero local secret exposure):
#   - Runs a one-off ECS Fargate task inside the private application subnets
#     using the deployed graphql-fargate task definition, whose container
#     already receives PGHOST, PGPORT, PGDATABASE, PGUSER, PGSSL, and
#     Secrets Manager-injected PGPASSWORD at runtime.
#   - Applies database/schema.sql and database/seed.sql using Node + pg.
#   - Inspects task exit code and CloudWatch logs to verify seed row count.
#   - Executes live end-to-end GraphQL smoke tests against API Gateway.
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

export AWS_REGION
export AWS_DEFAULT_REGION="${AWS_REGION}"

echo "=================================================================="
echo " Step 0: Pre-Flight Checks (Profile: ${AWS_PROFILE}, Region: ${AWS_REGION})"
echo "=================================================================="

for cmd in aws terraform jq base64 curl; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "ERROR: Required command '${cmd}' not found in PATH." >&2
    exit 1
  fi
done

for f in database/schema.sql database/seed.sql; do
  if [[ ! -f "${f}" ]]; then
    echo "ERROR: Missing SQL file '${f}'." >&2
    exit 1
  fi
done

CALLER_ARN=$(aws sts get-caller-identity --query 'Arn' --output text)
echo "Authenticated AWS Identity: ${CALLER_ARN}"
if [[ "${CALLER_ARN}" == *"agy-auditor"* ]]; then
  echo "ERROR: Resolved identity is read-only 'agy-auditor'. Check AWS_PROFILE=${AWS_PROFILE}." >&2
  exit 1
fi

echo ""
echo "=================================================================="
echo " Step 1: Resolve ECS Networking & Task Definition from Terraform"
echo "=================================================================="
ECS_CLUSTER=$(terraform -chdir=infra output -raw ecs_cluster_name)
ECS_SERVICE=$(terraform -chdir=infra output -raw ecs_service_name)
ECS_TASK_FAMILY=$(terraform -chdir=infra output -raw ecs_task_definition_family)
SUBNETS_JSON=$(terraform -chdir=infra output -json private_app_subnet_ids)
FARGATE_SGS_JSON=$(aws ecs describe-services \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --services "${ECS_SERVICE}" \
  --query 'services[0].networkConfiguration.awsvpcConfiguration.securityGroups' \
  --output json)

LOG_GROUP=$(aws ecs describe-task-definition \
  --region "${AWS_REGION}" \
  --task-definition "${ECS_TASK_FAMILY}" \
  --query 'taskDefinition.containerDefinitions[0].logConfiguration.options."awslogs-group"' \
  --output text)
LOG_PREFIX=$(aws ecs describe-task-definition \
  --region "${AWS_REGION}" \
  --task-definition "${ECS_TASK_FAMILY}" \
  --query 'taskDefinition.containerDefinitions[0].logConfiguration.options."awslogs-stream-prefix"' \
  --output text)

echo "ECS Cluster        : ${ECS_CLUSTER}"
echo "Task Definition    : ${ECS_TASK_FAMILY}"
echo "Private Subnets    : ${SUBNETS_JSON}"
echo "Fargate SecurityGrp: ${FARGATE_SGS_JSON}"
echo "CloudWatch LogGrp  : ${LOG_GROUP}"

echo ""
echo "=================================================================="
echo " Step 2: Run One-Off ECS Fargate Task to Apply schema.sql & seed.sql"
echo "=================================================================="
SCHEMA_B64=$(base64 < database/schema.sql | tr -d '\n')
SEED_B64=$(base64 < database/seed.sql | tr -d '\n')

NODE_SCRIPT='
const { Pool } = require("pg");
(async () => {
  const pool = new Pool({
    host: process.env.PGHOST,
    port: Number(process.env.PGPORT || 5432),
    database: process.env.PGDATABASE,
    user: process.env.PGUSER,
    password: process.env.PGPASSWORD,
    ssl: process.env.PGSSL === "true" ? { rejectUnauthorized: false } : false
  });
  const schemaSql = Buffer.from(process.env.SCHEMA_B64, "base64").toString("utf8");
  const seedSql = Buffer.from(process.env.SEED_B64, "base64").toString("utf8");
  await pool.query(schemaSql);
  console.log("Applied database/schema.sql successfully.");
  await pool.query(seedSql);
  console.log("Applied database/seed.sql successfully.");
  const res = await pool.query("SELECT COUNT(*)::int AS item_count FROM items;");
  console.log("Verified items table row count:", res.rows[0].item_count);
  await pool.end();
})().catch((err) => {
  console.error("DB initialization failed:", err.message);
  process.exit(1);
});
'

OVERRIDES_JSON=$(jq -nc \
  --arg schema "${SCHEMA_B64}" \
  --arg seed "${SEED_B64}" \
  --arg script "${NODE_SCRIPT}" \
  '{
    containerOverrides: [
      {
        name: "graphql-fargate",
        command: ["node", "-e", $script],
        environment: [
          { name: "SCHEMA_B64", value: $schema },
          { name: "SEED_B64", value: $seed }
        ]
      }
    ]
  }')

NETWORK_CONFIG_JSON=$(jq -nc \
  --argjson subnets "${SUBNETS_JSON}" \
  --argjson sgs "${FARGATE_SGS_JSON}" \
  '{
    awsvpcConfiguration: {
      subnets: $subnets,
      securityGroups: $sgs,
      assignPublicIp: "DISABLED"
    }
  }')

TASK_ARN=$(aws ecs run-task \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --task-definition "${ECS_TASK_FAMILY}" \
  --launch-type FARGATE \
  --network-configuration "${NETWORK_CONFIG_JSON}" \
  --overrides "${OVERRIDES_JSON}" \
  --query 'tasks[0].taskArn' \
  --output text)

if [[ -z "${TASK_ARN}" || "${TASK_ARN}" == "None" ]]; then
  echo "ERROR: Failed to start ECS initialization task." >&2
  exit 1
fi

TASK_ID="${TASK_ARN##*/}"
echo "Started DB init task: ${TASK_ARN}"
echo "Waiting for task to complete..."

aws ecs wait tasks-stopped \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --tasks "${TASK_ARN}"

EXIT_CODE=$(aws ecs describe-tasks \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --tasks "${TASK_ARN}" \
  --query 'tasks[0].containers[0].exitCode' \
  --output text)

STOPPED_REASON=$(aws ecs describe-tasks \
  --region "${AWS_REGION}" \
  --cluster "${ECS_CLUSTER}" \
  --tasks "${TASK_ARN}" \
  --query 'tasks[0].stoppedReason' \
  --output text)

LOG_STREAM="${LOG_PREFIX}/graphql-fargate/${TASK_ID}"
echo ""
echo "--- CloudWatch Task Logs (${LOG_STREAM}) ---"
aws logs get-log-events \
  --region "${AWS_REGION}" \
  --log-group-name "${LOG_GROUP}" \
  --log-stream-name "${LOG_STREAM}" \
  --query 'events[].message' \
  --output text || true
echo "--------------------------------------------"

if [[ "${EXIT_CODE}" != "0" ]]; then
  echo "ERROR: DB initialization task failed (exitCode=${EXIT_CODE}, reason=${STOPPED_REASON})." >&2
  exit 1
fi
echo "VERIFIED: RDS schema and seed data initialized (exitCode=0)."

echo ""
echo "=================================================================="
echo " Step 3: End-to-End GraphQL API Smoke Tests"
echo "=================================================================="
if aws cloudformation describe-stacks --region "${AWS_REGION}" --stack-name "${SAM_STACK_NAME}" >/dev/null 2>&1; then
  QUERY_URL=$(aws cloudformation describe-stacks \
    --region "${AWS_REGION}" \
    --stack-name "${SAM_STACK_NAME}" \
    --query "Stacks[0].Outputs[?OutputKey=='GraphqlQueryUrl'].OutputValue" \
    --output text)

  echo "Testing Lambda -> RDS direct query on ${QUERY_URL}..."
  ITEMS_RESP=$(curl -fsS -X POST "${QUERY_URL}" \
    -H "content-type: application/json" \
    -d '{"query":"query { items { id title status priority } }"}')
  echo "${ITEMS_RESP}" | jq -e '.data.items | length >= 4' >/dev/null
  echo "VERIFIED: items query returned $(echo "${ITEMS_RESP}" | jq '.data.items | length') items."

  echo "Testing Lambda -> Internal ALB -> ECS Fargate -> RDS query on ${QUERY_URL}..."
  STATS_RESP=$(curl -fsS -X POST "${QUERY_URL}" \
    -H "content-type: application/json" \
    -d '{"query":"query { itemStats { total todo inProgress done highPriority } }"}')
  echo "${STATS_RESP}" | jq -e '.data.itemStats.total >= 4' >/dev/null
  echo "VERIFIED: itemStats = $(echo "${STATS_RESP}" | jq -c '.data.itemStats')"
else
  echo "NOTE: SAM stack '${SAM_STACK_NAME}' not found yet; skipping API Gateway smoke tests."
fi
