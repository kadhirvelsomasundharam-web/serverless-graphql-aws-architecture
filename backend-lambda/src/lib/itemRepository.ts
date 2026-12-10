import { Pool } from 'pg';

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

export interface CreateItemInput {
  title: string;
  description?: string;
  status?: ItemStatus;
  priority?: ItemPriority;
}

export interface LambdaItemRepository {
  listItems(filter?: { status?: ItemStatus; limit?: number; offset?: number }): Promise<ItemRecord[]>;
  getItemById(id: string): Promise<ItemRecord | null>;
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

export function createLambdaItemRepository(getPool: () => Promise<Pool>): LambdaItemRepository {
  return {
    async listItems(filter = {}) {
      const pool = await getPool();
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
      const pool = await getPool();
      const result = await pool.query<ItemRow>(
        `SELECT id, title, description, status, priority, created_at, updated_at
         FROM items
         WHERE id = $1`,
        [id]
      );
      return result.rows[0] ? mapRow(result.rows[0]) : null;
    },

    async createItem(input: CreateItemInput) {
      const title = input.title.trim();
      if (!title) {
        throw new Error('Item title must not be empty');
      }
      const pool = await getPool();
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
      const pool = await getPool();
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
      const pool = await getPool();
      const result = await pool.query('DELETE FROM items WHERE id = $1', [id]);
      return (result.rowCount ?? 0) > 0;
    },
  };
}
