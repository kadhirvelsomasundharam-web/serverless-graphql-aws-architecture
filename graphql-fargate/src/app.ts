import { ApolloServer } from '@apollo/server';
import { expressMiddleware } from '@as-integrations/express4';
import cors from 'cors';
import express, { Express } from 'express';
import { ItemRepository } from './db';
import { createResolvers, typeDefs } from './schema';

export interface AppDependencies {
  repository: ItemRepository;
  checkDatabase: () => Promise<boolean>;
}

export async function createApp(deps: AppDependencies): Promise<{
  app: Express;
  apolloServer: ApolloServer;
}> {
  const app = express();
  const apolloServer = new ApolloServer({
    typeDefs,
    resolvers: createResolvers(deps.repository),
  });

  await apolloServer.start();

  app.use(cors());
  app.use(express.json({ limit: '1mb' }));

  // ALB target group health check endpoint
  app.get('/health', async (_req, res) => {
    try {
      const dbOk = await deps.checkDatabase();
      if (!dbOk) {
        res.status(503).json({ status: 'unhealthy', database: 'disconnected' });
        return;
      }
      res.status(200).json({ status: 'ok', database: 'connected' });
    } catch {
      res.status(503).json({ status: 'unhealthy', database: 'error' });
    }
  });

  app.use('/graphql', expressMiddleware(apolloServer));

  return { app, apolloServer };
}
