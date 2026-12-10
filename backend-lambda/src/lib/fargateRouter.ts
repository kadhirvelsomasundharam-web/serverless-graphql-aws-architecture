import { FieldNode, Kind, OperationDefinitionNode, SelectionSetNode, parse } from 'graphql';

const COMPLEX_ROOT_FIELDS = new Set(['itemStats', 'searchItems', 'bulkUpdateStatus']);
const MAX_SIMPLE_DEPTH = 3;

export interface GraphQLRequestPayload {
  query: string;
  operationName?: string;
  variables?: Record<string, unknown>;
}

function getSelectionDepth(selectionSet: SelectionSetNode | undefined, currentDepth = 0): number {
  if (!selectionSet || selectionSet.selections.length === 0) {
    return currentDepth;
  }
  let maxDepth = currentDepth;
  for (const selection of selectionSet.selections) {
    if (selection.kind === Kind.FIELD) {
      const childDepth = getSelectionDepth(selection.selectionSet, currentDepth + 1);
      if (childDepth > maxDepth) {
        maxDepth = childDepth;
      }
    } else if (selection.kind === Kind.INLINE_FRAGMENT) {
      const childDepth = getSelectionDepth(selection.selectionSet, currentDepth);
      if (childDepth > maxDepth) {
        maxDepth = childDepth;
      }
    }
  }
  return maxDepth;
}

export function isComplexGraphQLOperation(query: string, operationName?: string): boolean {
  const document = parse(query);
  const operations = document.definitions.filter(
    (def): def is OperationDefinitionNode => def.kind === Kind.OPERATION_DEFINITION
  );

  const targetOp =
    operationName && operations.length > 1
      ? operations.find((op) => op.name?.value === operationName)
      : operations[0];

  if (!targetOp) {
    return false;
  }

  for (const selection of targetOp.selectionSet.selections) {
    if (selection.kind === Kind.FIELD) {
      const fieldNode = selection as FieldNode;
      if (COMPLEX_ROOT_FIELDS.has(fieldNode.name.value)) {
        return true;
      }
    }
  }

  return getSelectionDepth(targetOp.selectionSet) > MAX_SIMPLE_DEPTH;
}

export async function forwardToFargate(
  payload: GraphQLRequestPayload,
  fargateUrl = process.env.FARGATE_GRAPHQL_URL,
  fetchImpl: typeof fetch = fetch
): Promise<{ statusCode: number; body: string; headers: Record<string, string> }> {
  if (!fargateUrl) {
    throw new Error('FARGATE_GRAPHQL_URL environment variable is required for complex operations');
  }

  const response = await fetchImpl(fargateUrl, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      'x-forwarded-by': 'aws-lambda',
    },
    body: JSON.stringify(payload),
  });

  const body = await response.text();
  return {
    statusCode: response.status,
    body,
    headers: {
      'content-type': response.headers.get('content-type') ?? 'application/json',
      'x-graphql-upstream': 'ecs-fargate',
    },
  };
}
