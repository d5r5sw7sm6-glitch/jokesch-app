import { readdir, readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import path from "node:path";
import type { Db } from "./db.js";

const dir = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../migrations");
const migrationsDir = dir.includes(`${path.sep}dist${path.sep}`) ? path.resolve(dir, "../../migrations") : dir;

/** Spielt alle noch nicht angewendeten SQL-Migrationen in Namensreihenfolge ein. */
export async function migrate(db: Db): Promise<string[]> {
  await db.query(`CREATE TABLE IF NOT EXISTS schema_migrations (
    name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())`);
  const done = new Set((await db.query("SELECT name FROM schema_migrations")).rows.map((r) => r.name));
  const files = (await readdir(migrationsDir)).filter((f) => f.endsWith(".sql")).sort();
  const applied: string[] = [];
  for (const f of files) {
    if (done.has(f)) continue;
    const sql = await readFile(path.join(migrationsDir, f), "utf8");
    const c = await db.connect();
    try {
      await c.query("BEGIN");
      await c.query(sql);
      await c.query("INSERT INTO schema_migrations (name) VALUES ($1)", [f]);
      await c.query("COMMIT");
      applied.push(f);
    } catch (e) {
      await c.query("ROLLBACK");
      throw new Error(`Migration ${f} fehlgeschlagen: ${(e as Error).message}`);
    } finally {
      c.release();
    }
  }
  return applied;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === path.resolve(process.argv[1])) {
  const { loadConfig } = await import("./config.js");
  const { createDb } = await import("./db.js");
  const db = createDb(loadConfig().DATABASE_URL);
  const applied = await migrate(db);
  console.log(applied.length ? `Angewendet: ${applied.join(", ")}` : "Datenbank ist aktuell.");
  await db.end();
}
