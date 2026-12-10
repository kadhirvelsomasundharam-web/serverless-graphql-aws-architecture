import { APIGatewayProxyEvent, Context, SNSEvent } from 'aws-lambda';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { createMutationHandler } from '../src/handlers/mutationHandler';
import { createQueryHandler } from '../src/handlers/queryHandler';
import { createSubscriptionNotifier } from '../src/handlers/subscriptionNotifier';
import { isComplexGraphQLOperation } from '../src/lib/fargateRouter';
import { CreateItemInput, ItemRecord, ItemStatus, LambdaItemRepository } from '../src/lib/itemRepository';
import { getDbCredentials, resetDbCacheForTests } from '../src/lib/secretsDb';

function makeApiEvent(body: unknown): APIGatewayProxyEvent {
  return {
    httpMethod: 'POST',
    path: '/graphql',
    headers: { 'content-type': 'application/json' },
    multiValueHeaders: {},
    queryStringParameters: null,
    multiValueQueryStringParameters: null,
    pathParameters: null,
    stageVariables: null,
    isBase64Encoded: false,
    body: JSON.stringify(body),
    requestContext: {} as APIGatewayProxyEvent['requestContext'],
    resource: '/graphql',
  };
}

const mockContext = {} as Context;

function createInMemoryRepo(): LambdaItemRepository {
  const store: ItemRecord[] = [
    {
      id: '11111111-1111-4111-8111-111111111101',
      title: 'Existing Item',
      description: 'Stored in RDS',
      status: 'TODO',
      priority: 'MEDIUM',
      createdAt: '2026-01-01T00:00:00.000Z',
      updatedAt: '2026-01-01T00:00:00.000Z',
    },
  ];

  return {
    async listItems() {
      return [...store];
    },
    async getItemById(id: string) {
      return store.find((i) => i.id === id) ?? null;
    },
    async createItem(input: CreateItemInput) {
      const item: ItemRecord = {
        id: `11111111-1111-4111-8111-11111111110${store.length + 1}`,
        title: input.title,
        description: input.description ?? '',
        status: input.status ?? 'TODO',
        priority: input.priority ?? 'MEDIUM',
        createdAt: new Date().toISOString(),
        updatedAt: new Date().toISOString(),
      };
      store.unshift(item);
      return item;
    },
    async updateItemStatus(id: string, status: ItemStatus) {
      const item = store.find((i) => i.id === id);
      if (!item) return null;
      item.status = status;
      return item;
    },
    async deleteItem(id: string) {
      const idx = store.findIndex((i) => i.id === id);
      if (idx === -1) return false;
      store.splice(idx, 1);
      return true;
    },
  };
}

describe('backend-lambda handlers', () => {
  beforeEach(() => {
    resetDbCacheForTests();
  });

  it('reads and caches RDS credentials from Secrets Manager', async () => {
    const send = vi.fn().mockResolvedValue({
      SecretString: JSON.stringify({
        username: 'rdsadmin',
        password: 'super-secret-value',
        host: 'rds.internal',
        port: 5432,
        dbname: 'itemsdb',
      }),
    });

    const first = await getDbCredentials('arn:aws:secretsmanager:us-east-1:123:secret:db', { send });
    const second = await getDbCredentials('arn:aws:secretsmanager:us-east-1:123:secret:db', { send });

    expect(first.username).toBe('rdsadmin');
    expect(second.password).toBe('super-secret-value');
    expect(send).toHaveBeenCalledTimes(1);
  });

  it('detects complex GraphQL operations for Fargate forwarding', () => {
    expect(isComplexGraphQLOperation('query { items { id title } }')).toBe(false);
    expect(isComplexGraphQLOperation('query { itemStats { total done } }')).toBe(true);
    expect(isComplexGraphQLOperation('query { searchItems(query: "vpc") { id } }')).toBe(true);
  });

  it('executes simple queries locally via Apollo Server and forwards complex queries to Fargate', async () => {
    const forwarder = vi.fn().mockResolvedValue({
      statusCode: 200,
      body: JSON.stringify({ data: { itemStats: { total: 4, todo: 2, inProgress: 1, done: 1 } } }),
      headers: { 'content-type': 'application/json', 'x-graphql-upstream': 'ecs-fargate' },
    });

    const queryHandler = createQueryHandler({
      repository: createInMemoryRepo(),
      forwarder,
    });

    const simpleRes = await queryHandler(
      makeApiEvent({ query: 'query { items { id title status } }' }),
      mockContext
    );
    expect(simpleRes.statusCode).toBe(200);
    expect(JSON.parse(simpleRes.body).data.items).toHaveLength(1);
    expect(forwarder).not.toHaveBeenCalled();

    const complexRes = await queryHandler(
      makeApiEvent({ query: 'query { itemStats { total todo inProgress done } }' }),
      mockContext
    );
    expect(complexRes.statusCode).toBe(200);
    expect(complexRes.headers?.['x-graphql-upstream']).toBe('ecs-fargate');
    expect(JSON.parse(complexRes.body).data.itemStats.total).toBe(4);
    expect(forwarder).toHaveBeenCalledTimes(1);
  });

  it('creates items in mutationHandler and publishes change notifications', async () => {
    const publish = vi.fn().mockResolvedValue(undefined);
    const mutationHandler = createMutationHandler({
      repository: createInMemoryRepo(),
      publisher: { publish },
    });

    const res = await mutationHandler(
      makeApiEvent({
        query: `mutation Create($input: CreateItemInput!) {
          createItem(input: $input) { id title status priority }
        }`,
        variables: {
          input: { title: 'Deploy Lambda', description: 'Use SAM', priority: 'HIGH' },
        },
      }),
      mockContext
    );

    expect(res.statusCode).toBe(200);
    const body = JSON.parse(res.body);
    expect(body.data.createItem.title).toBe('Deploy Lambda');
    expect(publish).toHaveBeenCalledWith(
      'ITEM_CREATED',
      expect.objectContaining({ title: 'Deploy Lambda' })
    );
  });

  it('formats and delivers SNS events in subscriptionNotifier', async () => {
    const deliver = vi.fn().mockResolvedValue(undefined);
    const notifier = createSubscriptionNotifier({ deliver });

    const snsEvent: SNSEvent = {
      Records: [
        {
          EventSource: 'aws:sns',
          EventVersion: '1.0',
          EventSubscriptionArn: 'arn:aws:sns:us-east-1:123:topic:sub',
          Sns: {
            Type: 'Notification',
            MessageId: 'msg-1',
            TopicArn: 'arn:aws:sns:us-east-1:123:topic',
            Subject: null,
            Message: JSON.stringify({
              eventType: 'ITEM_CREATED',
              item: { id: '123', title: 'Test Item' },
              timestamp: '2026-01-01T00:00:00.000Z',
            }),
            Timestamp: '2026-01-01T00:00:00.000Z',
            SignatureVersion: '1',
            Signature: 'sig',
            SigningCertUrl: 'https://sns.us-east-1.amazonaws.com/cert.pem',
            UnsubscribeUrl: 'https://sns.us-east-1.amazonaws.com/unsub',
            MessageAttributes: {},
          },
        },
      ],
    };

    const result = await notifier(snsEvent);
    expect(result.processed).toBe(1);
    expect(deliver).toHaveBeenCalledWith(
      expect.objectContaining({
        type: 'GQL_DATA',
        payload: {
          data: {
            itemChanged: expect.objectContaining({
              eventType: 'ITEM_CREATED',
              item: { id: '123', title: 'Test Item' },
            }),
          },
        },
      })
    );
  });
});
