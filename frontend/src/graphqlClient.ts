export type ItemStatus = 'TODO' | 'IN_PROGRESS' | 'DONE';
export type ItemPriority = 'LOW' | 'MEDIUM' | 'HIGH';

export interface Item {
  id: string;
  title: string;
  description: string;
  status: ItemStatus;
  priority: ItemPriority;
  createdAt: string;
}

export interface CreateItemInput {
  title: string;
  description?: string;
  priority?: ItemPriority;
}

const DEFAULT_GRAPHQL_URL = 'http://localhost:4000/graphql';

export function getGraphqlUrl(): string {
  return import.meta.env.VITE_GRAPHQL_URL || DEFAULT_GRAPHQL_URL;
}

export function getMutationUrl(): string {
  return import.meta.env.VITE_GRAPHQL_MUTATION_URL || getGraphqlUrl();
}

async function executeGraphQL<T>(
  endpoint: string,
  query: string,
  variables?: Record<string, unknown>
): Promise<T> {
  const response = await fetch(endpoint, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ query, variables }),
  });

  if (!response.ok) {
    throw new Error(`GraphQL request failed (${response.status})`);
  }

  const payload = (await response.json()) as {
    data?: T;
    errors?: Array<{ message: string }>;
  };

  if (payload.errors?.length) {
    throw new Error(payload.errors.map((e) => e.message).join('; '));
  }

  if (!payload.data) {
    throw new Error('GraphQL response returned no data');
  }

  return payload.data;
}

const ITEMS_QUERY = `
  query ListItems {
    items {
      id
      title
      description
      status
      priority
      createdAt
    }
  }
`;

const CREATE_ITEM_MUTATION = `
  mutation CreateItem($input: CreateItemInput!) {
    createItem(input: $input) {
      id
      title
      description
      status
      priority
      createdAt
    }
  }
`;

export async function fetchItems(endpoint = getGraphqlUrl()): Promise<Item[]> {
  const data = await executeGraphQL<{ items: Item[] }>(endpoint, ITEMS_QUERY);
  return data.items;
}

export async function createItem(
  input: CreateItemInput,
  endpoint = getMutationUrl()
): Promise<Item> {
  const data = await executeGraphQL<{ createItem: Item }>(endpoint, CREATE_ITEM_MUTATION, {
    input,
  });
  return data.createItem;
}
