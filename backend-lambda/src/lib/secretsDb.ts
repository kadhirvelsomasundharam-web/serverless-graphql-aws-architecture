import { GetSecretValueCommand, SecretsManagerClient } from '@aws-sdk/client-secrets-manager';
import { Pool } from 'pg';

export interface DbCredentials {
  username: string;
  password: string;
  host?: string;
  port?: number;
  dbname?: string;
}

const secretsClient = new SecretsManagerClient({});

let cachedCredentials: DbCredentials | null = null;
let cachedPool: Pool | null = null;

export async function getDbCredentials(
  secretArn = process.env.DB_SECRET_ARN,
  client: Pick<SecretsManagerClient, 'send'> = secretsClient
): Promise<DbCredentials> {
  if (cachedCredentials) {
    return cachedCredentials;
  }

  if (!secretArn) {
    throw new Error('DB_SECRET_ARN environment variable is required');
  }

  const response = await client.send(new GetSecretValueCommand({ SecretId: secretArn }));
  if (!response.SecretString) {
    throw new Error('Secrets Manager secret value is empty');
  }

  const parsed = JSON.parse(response.SecretString) as Partial<DbCredentials>;
  if (!parsed.username || !parsed.password) {
    throw new Error('Database secret is missing username or password');
  }

  cachedCredentials = {
    username: parsed.username,
    password: parsed.password,
    host: parsed.host ?? process.env.DB_HOST,
    port: parsed.port ?? Number(process.env.DB_PORT ?? 5432),
    dbname: parsed.dbname ?? process.env.DB_NAME ?? 'itemsdb',
  };

  return cachedCredentials;
}

export async function getDbPool(): Promise<Pool> {
  if (cachedPool) {
    return cachedPool;
  }

  const creds = await getDbCredentials();
  const sslEnabled = process.env.PGSSL !== 'false';

  cachedPool = new Pool({
    host: creds.host ?? process.env.DB_HOST ?? 'localhost',
    port: creds.port ?? Number(process.env.DB_PORT ?? 5432),
    database: creds.dbname ?? process.env.DB_NAME ?? 'itemsdb',
    user: creds.username,
    password: creds.password,
    ssl: sslEnabled ? { rejectUnauthorized: false } : false,
    max: 5,
    idleTimeoutMillis: 30_000,
    connectionTimeoutMillis: 5_000,
  });

  return cachedPool;
}

export function resetDbCacheForTests(): void {
  cachedCredentials = null;
  cachedPool = null;
}
