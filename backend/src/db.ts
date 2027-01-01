import { Pool } from '@neondatabase/serverless';

export interface Client {
  query(text: string, params?: unknown[]): Promise<{ rows: any[]; rowCount: number | null }>;
  release(): void;
}

export interface Database {
  connect(): Promise<Client>;
}

export class DatabaseNotConfigured extends Error {}

let database: Database | null = null;

/** Replaces the database. Tests use it to run against a local one. */
export function useDatabase(replacement: Database | null): void {
  database = replacement;
}

function getDatabase(): Database {
  if (!database) {
    const connectionString = process.env.NEON_DATABASE_URL || process.env.DATABASE_URL;
    if (!connectionString) throw new DatabaseNotConfigured('NEON_DATABASE_URL is not set');
    database = new Pool({ connectionString }) as unknown as Database;
  }
  return database;
}

/** Runs one statement outside any space. Only licensing uses it: meeting data goes through `inSpace`. */
export async function query<T = any>(text: string, params: unknown[] = []): Promise<T[]> {
  const client = await getDatabase().connect();
  try {
    return (await client.query(text, params)).rows;
  } finally {
    client.release();
  }
}

/** Runs `work` in one transaction that can see only `spaceId`, one at a time for each space. */
export async function inSpace<T>(spaceId: string, work: (client: Client) => Promise<T>): Promise<T> {
  const client = await getDatabase().connect();
  try {
    await client.query('BEGIN');
    await client.query("SELECT set_config('app.current_space_id', $1, true)", [spaceId]);
    await client.query('SELECT pg_advisory_xact_lock(hashtext($1))', [spaceId]);
    const result = await work(client);
    await client.query('COMMIT');
    return result;
  } catch (error) {
    await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}
