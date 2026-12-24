import pg from "pg";

export type Db = pg.Pool;

export function createDb(url: string): Db {
  // Ohne Wartezeitgrenze hingen Anfragen für immer, wenn alle Verbindungen belegt sind
  const pool = new pg.Pool({ connectionString: url, max: 10, connectionTimeoutMillis: 10_000 });
  // Ohne Empfänger beendet Node den ganzen Server, wenn die Datenbank eine ruhende Verbindung schließt (z. B. Neustart)
  pool.on("error", (e) => console.error(`Verbindung zur Datenbank abgebrochen: ${e.message}`));
  // dasselbe für Verbindungen, die gerade in einer Transaktion stecken; die laufende Abfrage meldet den Fehler selbst
  pool.on("connect", (c) => c.on("error", () => {}));
  return pool;
}

/** Führt fn in einer Transaktion aus. */
export async function tx<T>(db: Db, fn: (c: pg.PoolClient) => Promise<T>): Promise<T> {
  const c = await db.connect();
  let broken: Error | undefined;
  try {
    await c.query("BEGIN");
    const r = await fn(c);
    await c.query("COMMIT");
    return r;
  } catch (e) {
    // Klappt das Zurückrollen nicht, ist die Verbindung hinüber: nicht wieder verwenden, der erste Fehler zählt
    await c.query("ROLLBACK").catch((err: Error) => { broken = err; });
    throw e;
  } finally {
    c.release(broken);
  }
}
