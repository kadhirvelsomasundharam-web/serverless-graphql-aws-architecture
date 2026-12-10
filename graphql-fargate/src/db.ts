import { Pool, PoolConfig } from 'pg';

export type ItemStatus = 'TODO' | 'IN_PROGRESS' | 'DONE';
export type ItemPriority = 'LOW' | 'MEDIUM' | 'HIGH';

export interface ItemRecord {
  id: string;
  title: string;
  description: string;
  status: ItemStatus;
  priority: ItemPriority;
  createdAt: string;
  updatedAt: string;
}

export interface ItemStats {
  total: number;
  todo: number;
  inProgress: number;
  done: number;
  highPriority: number;
}

export interface CreateItemInput {
  title: string;
  description?: string;
  status?: ItemStatus;
  priority?: ItemPriority;
}

export interface ItemRepository {
  listItems(filter?: { status?: ItemStatus; limit?: number; offset?: number }): Promise<ItemRecord[]>;
  getItemById(id: string): Promise<ItemRecord | null>;
  searchItems(query: string, status?: ItemStatus): Promise<ItemRecord[]>;
  getItemStats(): Promise<ItemStats>;
  createItem(input: CreateItemInput): Promise<ItemRecord>;
  updateItemStatus(id: string, status: ItemStatus): Promise<ItemRecord | null>;
  deleteItem(id: string): Promise<boolean>;
}

interface ItemRow {
  id: string;
  title: string;
  description: string;
  status: ItemStatus;
  priority: ItemPriority;
  created_at: Date | string;
  updated_at: Date | string;
}

function mapRow(row: ItemRow): ItemRecord {
  return {
    id: row.id,
    title: row.title,
    description: row.description,
    status: row.status,
    priority: row.priority,
    createdAt: new Date(row.created_at).toISOString(),
    updatedAt: new Date(row.updated_at).toISOString(),
  };
}

export function createPoolFromEnv(): Pool {
  const sslEnabled = process.env.PGSSL === 'true';
  const config: PoolConfig = process.env.DATABASE_URL
    ? {
        connectionString: process.env.DATABASE_URL,
        ssl: sslEnabled ? { rejectUnauthorized: false } : false,
      }
    : {
        host: process.env.PGHOST ?? 'localhost',
        port: Number(process.env.PGPORT ?? 5432),
        database: process.env.PGDATABASE ?? 'itemsdb',
        user: process.env.PGUSER ?? 'postgres',
        password: process.env.PGPASSWORD ?? 'postgres',
        ssl: sslEnabled ? { rejectUnauthorized: false } : false,
      };

  return new Pool({
    ...config,
    max: Number(process.env.PGPOOL_MAX ?? 10),
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 5_000,
  });
}

export function createPgItemRepository(pool: Pool): ItemRepository {
  return {
    async listItems(filter = {}) {
      const limit = Math.min(Math.max(filter.limit ?? 50, 1), 200);
      const offset = Math.max(filter.offset ?? 0, 0);

      if (filter.status) {
        const result = await pool.query<ItemRow>(
          `SELECT id, title, description, status, priority, created_at, updated_at
           FROM items
           WHERE status = $1
           ORDER BY created_at DESC
           LIMIT $2 OFFSET $3`,
          [filter.status, limit, offset]
        );
        return result.rows.map(mapRow);
      }

      const result = await pool.query<ItemRow>(
        `SELECT id, title, description, status, priority, created_at, updated_at
         FROM items
         ORDER BY created_at DESC
         LIMIT $1 OFFSET $2`,
        [limit, offset]
      );
      return result.rows.map(mapRow);
    },

    async getItemById(id: string) {
      const result = await pool.query<ItemRow>(
        `SELECT id, title, description, status, priority, created_at, updated_at
         FROM items
         WHERE id = $1`,
        [id]
      );
      return result.rows[0] ? mapRow(result.rows[0]) : null;
    },

    async searchItems(query: string, status?: ItemStatus) {
      const pattern = `%${query.trim()}%`;
      if (status) {
        const result = await pool.query<ItemRow>(
          `SELECT id, title, description, status, priority, created_at, updated_at
           FROM items
           WHERE status = $1 AND (title ILIKE $2 OR description ILIKE $2)
           ORDER BY created_at DESC
           LIMIT 100`,
          [status, pattern]
        );
        return result.rows.map(mapRow);
      }

      const result = await pool.query<ItemRow>(
        `SELECT id, title, description, status, priority, created_at, updated_at
         FROM items
         WHERE title ILIKE $1 OR description ILIKE $1
         ORDER BY created_at DESC
         LIMIT 100`,
        [pattern]
      );
      return result.rows.map(mapRow);
    },

    async getItemStats() {
      const result = await pool.query<{
        total: string;
        todo: string;
        in_progress: string;
        done: string;
        high_priority: string;
      }>(
        `SELECT
           COUNT(*)::text AS total,
           COUNT(*) FILTER (WHERE status = 'TODO')::text AS todo,
           COUNT(*) FILTER (WHERE status = 'IN_PROGRESS')::text AS in_progress,
           COUNT(*) FILTER (WHERE status = 'DONE')::text AS done,
           COUNT(*) FILTER (WHERE priority = 'HIGH')::text AS high_priority
         FROM items`
      );
      const row = result.rows[0];
      return {
        total: Number(row?.total ?? 0),
        todo: Number(row?.todo ?? 0),
        inProgress: Number(row?.in_progress ?? 0),
        done: Number(row?.done ?? 0),
        highPriority: Number(row?.high_priority ?? 0),
      };
    },

    async createItem(input: CreateItemInput) {
      const title = input.title.trim();
      if (!title) {
        throw new Error('Item title must not be empty');
      }
      const result = await pool.query<ItemRow>(
        `INSERT INTO items (title, description, status, priority)
         VALUES ($1, $2, $3, $4)
         RETURNING id, title, description, status, priority, created_at, updated_at`,
        [
          title,
          (input.description ?? '').trim(),
          input.status ?? 'TODO',
          input.priority ?? 'MEDIUM',
        ]
      );
      return mapRow(result.rows[0]);
    },

    async updateItemStatus(id: string, status: ItemStatus) {
      const result = await pool.query<ItemRow>(
        `UPDATE items
         SET status = $2
         WHERE id = $1
         RETURNING id, title, description, status, priority, created_at, updated_at`,
        [id, status]
      );
      return result.rows[0] ? mapRow(result.rows[0]) : null;
    },

    async deleteItem(id: string) {
      const result = await pool.query('DELETE FROM items WHERE id = $1', [id]);
      return (result.rowCount ?? 0) > 0;
    },
  };
}
