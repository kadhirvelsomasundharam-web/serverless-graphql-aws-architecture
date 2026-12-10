import { CreateItemInput, ItemStatus, LambdaItemRepository } from './itemRepository';

export const typeDefs = `#graphql
  enum ItemStatus {
    TODO
    IN_PROGRESS
    DONE
  }

  enum ItemPriority {
    LOW
    MEDIUM
    HIGH
  }

  type Item {
    id: ID!
    title: String!
    description: String!
    status: ItemStatus!
    priority: ItemPriority!
    createdAt: String!
    updatedAt: String!
  }

  input CreateItemInput {
    title: String!
    description: String
    status: ItemStatus
    priority: ItemPriority
  }

  type Query {
    items(status: ItemStatus, limit: Int, offset: Int): [Item!]!
    item(id: ID!): Item
  }

  type Mutation {
    createItem(input: CreateItemInput!): Item!
    updateItemStatus(id: ID!, status: ItemStatus!): Item
    deleteItem(id: ID!): Boolean!
  }
`;

export interface MutationEventPublisher {
  publish(eventType: 'ITEM_CREATED' | 'ITEM_UPDATED' | 'ITEM_DELETED', payload: unknown): Promise<void>;
}

export function createResolvers(
  repository: LambdaItemRepository,
  publisher?: MutationEventPublisher
) {
  return {
    Query: {
      items: (_parent: unknown, args: { status?: ItemStatus; limit?: number; offset?: number }) =>
        repository.listItems(args),
      item: (_parent: unknown, args: { id: string }) => repository.getItemById(args.id),
    },
    Mutation: {
      createItem: async (_parent: unknown, args: { input: CreateItemInput }) => {
        const created = await repository.createItem(args.input);
        await publisher?.publish('ITEM_CREATED', created);
        return created;
      },
      updateItemStatus: async (_parent: unknown, args: { id: string; status: ItemStatus }) => {
        const updated = await repository.updateItemStatus(args.id, args.status);
        if (updated) {
          await publisher?.publish('ITEM_UPDATED', updated);
        }
        return updated;
      },
      deleteItem: async (_parent: unknown, args: { id: string }) => {
        const deleted = await repository.deleteItem(args.id);
        if (deleted) {
          await publisher?.publish('ITEM_DELETED', { id: args.id });
        }
        return deleted;
      },
    },
  };
}
