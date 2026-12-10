import { AddressInfo } from 'node:net';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { createApp } from '../src/app';
import { CreateItemInput, ItemRecord, ItemRepository, ItemStatus } from '../src/db';

function createInMemoryRepository(): ItemRepository {
  const store: ItemRecord[] = [
    {
      id: '11111111-1111-4111-8111-111111111101',
      title: 'Seed Item',
      description: 'Initial test item',
      status: 'TODO',
      priority: 'HIGH',
      createdAt: '2026-01-01T00:00:00.000Z',
      updatedAt: '2026-01-01T00:00:00.000Z',
    },
  ];

  return {
    async listItems(filter = {}) {
      return filter.status ? store.filter((i) => i.status === filter.status) : [...store];
    },
    async getItemById(id: string) {
      return store.find((i) => i.id === id) ?? null;
    },
    async searchItems(query: string, status?: ItemStatus) {
      const q = query.toLowerCase();
      return store.filter(
        (i) =>
          (!status || i.status === status) &&
          (i.title.toLowerCase().includes(q) || i.description.toLowerCase().includes(q))
      );
    },
    async getItemStats() {
      return {
        total: store.length,
        todo: store.filter((i) => i.status === 'TODO').length,
        inProgress: store.filter((i) => i.status === 'IN_PROGRESS').length,
        done: store.filter((i) => i.status === 'DONE').length,
        highPriority: store.filter((i) => i.priority === 'HIGH').length,
      };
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
      item.updatedAt = new Date().toISOString();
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

describe('graphql-fargate service', () => {
  let baseUrl = '';
  let closeServer: () => Promise<void>;
  let dbHealthy = true;

  beforeAll(async () => {
    const { app, apolloServer } = await createApp({
      repository: createInMemoryRepository(),
      checkDatabase: async () => dbHealthy,
    });
    const server = app.listen(0, '127.0.0.1');
    await new Promise<void>((resolve) => server.once('listening', resolve));
    const addr = server.address() as AddressInfo;
    baseUrl = `http://127.0.0.1:${addr.port}`;
    closeServer = async () => {
      await apolloServer.stop();
      await new Promise<void>((resolve, reject) =>
        server.close((err) => (err ? reject(err) : resolve()))
      );
    };
  });

  afterAll(async () => {
    await closeServer();
  });

  it('responds 200 on /health when database is reachable', async () => {
    dbHealthy = true;
    const res = await fetch(`${baseUrl}/health`);
    expect(res.status).toBe(200);
    await expect(res.json()).resolves.toEqual({ status: 'ok', database: 'connected' });
  });

  it('responds 503 on /health when database is disconnected', async () => {
    dbHealthy = false;
    const res = await fetch(`${baseUrl}/health`);
    expect(res.status).toBe(503);
    await expect(res.json()).resolves.toEqual({ status: 'unhealthy', database: 'disconnected' });
    dbHealthy = true;
  });

  it('queries items and itemStats and creates a new item via /graphql', async () => {
    const queryRes = await fetch(`${baseUrl}/graphql`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        query: `query { items { id title status } itemStats { total todo highPriority } }`,
      }),
    });
    expect(queryRes.status).toBe(200);
    const queryJson = (await queryRes.json()) as {
      data: { items: ItemRecord[]; itemStats: { total: number; todo: number; highPriority: number } };
    };
    expect(queryJson.data.items).toHaveLength(1);
    expect(queryJson.data.itemStats).toEqual({ total: 1, todo: 1, highPriority: 1 });

    const mutationRes = await fetch(`${baseUrl}/graphql`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({
        query: `mutation Create($input: CreateItemInput!) {
          createItem(input: $input) { id title status priority }
        }`,
        variables: {
          input: { title: 'Fargate Task', description: 'Verify container build', priority: 'HIGH' },
        },
      }),
    });
    expect(mutationRes.status).toBe(200);
    const mutationJson = (await mutationRes.json()) as {
      data: { createItem: ItemRecord };
    };
    expect(mutationJson.data.createItem.title).toBe('Fargate Task');
    expect(mutationJson.data.createItem.status).toBe('TODO');
  });
});
