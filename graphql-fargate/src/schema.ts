import { CreateItemInput, ItemRepository, ItemStatus } from './db';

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

  type ItemStats {
    total: Int!
    todo: Int!
    inProgress: Int!
    done: Int!
    highPriority: Int!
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
    searchItems(query: String!, status: ItemStatus): [Item!]!
    itemStats: ItemStats!
  }

  type Mutation {
    createItem(input: CreateItemInput!): Item!
    updateItemStatus(id: ID!, status: ItemStatus!): Item
    deleteItem(id: ID!): Boolean!
  }
`;

export function createResolvers(repository: ItemRepository) {
  return {
    Query: {
      items: (_parent: unknown, args: { status?: ItemStatus; limit?: number; offset?: number }) =>
        repository.listItems(args),
      item: (_parent: unknown, args: { id: string }) => repository.getItemById(args.id),
      searchItems: (_parent: unknown, args: { query: string; status?: ItemStatus }) =>
        repository.searchItems(args.query, args.status),
      itemStats: () => repository.getItemStats(),
    },
    Mutation: {
      createItem: (_parent: unknown, args: { input: CreateItemInput }) =>
        repository.createItem(args.input),
      updateItemStatus: (_parent: unknown, args: { id: string; status: ItemStatus }) =>
        repository.updateItemStatus(args.id, args.status),
      deleteItem: (_parent: unknown, args: { id: string }) => repository.deleteItem(args.id),
    },
  };
}
