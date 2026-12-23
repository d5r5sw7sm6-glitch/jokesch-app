import pg from "pg";

export type Db = pg.Pool;

export function createDb(url: string): Db {
  // Ohne Wartezeitgrenze hingen Anfragen für immer, wenn alle Verbindungen belegt sind
  return new pg.Pool({ connectionString: url, max: 10, connectionTimeoutMillis: 10_000 });
}

/** Führt fn in einer Transaktion aus. */
export async function tx<T>(db: Db, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
  const c = await db.connect();
  try {
    await c.query("BEGIN");
    const r = await fn(c);
    await c.query("COMMIT");
    return r;
  } catch (e) {
    await c.query("ROLLBACK");
    throw e;
  } finally {
    c.release();
  }
}
