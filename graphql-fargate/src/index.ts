import { createApp } from './app';
import { createPgItemRepository, createPoolFromEnv } from './db';

async function main() {
  const port = Number(process.env.PORT ?? 4000);
  const pool = createPoolFromEnv();
  const repository = createPgItemRepository(pool);

  const { app, apolloServer } = await createApp({
    repository,
    checkDatabase: async () => {
      await pool.query('SELECT 1');
      return true;
    },
  });

  const server = app.listen(port, '0.0.0.0', () => {
    console.log(JSON.stringify({ level: 'info', message: `graphql-fargate listening on :${port}` }));
  });

  const shutdown = async (signal: string) => {
    console.log(JSON.stringify({ level: 'info', message: `Received ${signal}, shutting down` }));
    server.close(async () => {
      await apolloServer.stop();
      await pool.end();
      process.exit(0);
    });
  };

  process.on('SIGINT', () => void shutdown('SIGINT'));
  process.on('SIGTERM', () => void shutdown('SIGTERM'));
}

main().catch((error) => {
  console.error(JSON.stringify({ level: 'error', message: 'Failed to start server', error: String(error) }));
  process.exit(1);
});
