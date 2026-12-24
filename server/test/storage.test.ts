import { mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { Readable } from "node:stream";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { createDb, tx } from "../src/db.js";
import { Storage } from "../src/storage.js";

describe("Dateien speichern", () => {
  let root: string;
  let storage: Storage;
  const put = (file: string, text: string, replace = false) => storage.save("P", file, Readable.from([Buffer.from(text)]), 1000, replace);
  const texts = async (dir: string) =>
    (await Promise.all((await readdir(path.join(root, dir))).map((n) => readFile(path.join(root, dir, n), "utf8")))).sort();

  beforeEach(async () => {
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    storage = new Storage(root);
  });
  afterAll(() => rm(root, { recursive: true, force: true }));

  it("verliert bei gleichzeitigem Hochladen unter demselben Namen keine Datei", async () => {
    const saved = await Promise.all(Array.from({ length: 20 }, (_, i) => put("Fotos/IMG.jpg", `bild ${i}`)));
    expect(new Set(saved.map((s) => s.name)).size).toBe(20);
    expect(await texts("P/Fotos")).toEqual(Array.from({ length: 20 }, (_, i) => `bild ${i}`).sort());
  });

  it("hebt beim gleichzeitigen Ersetzen jede Fassung auf", async () => {
    await put("a.txt", "erste");
    await Promise.all(Array.from({ length: 10 }, (_, i) => put("a.txt", `neu ${i}`, true)));
    const all = [await readFile(path.join(root, "P/a.txt"), "utf8"), ...(await texts("P/Alte Fassungen"))].sort();
    expect(all).toEqual(["erste", ...Array.from({ length: 10 }, (_, i) => `neu ${i}`)].sort());
  });

  it("lässt bei einem Fehler die vorhandene Datei stehen", async () => {
    await put("a.txt", "alt");
    await expect(put("a.txt", "x".repeat(2000), true)).rejects.toMatchObject({ status: 413 });
    expect(await readdir(path.join(root, "P"))).toEqual(["a.txt"]);
    expect(await readFile(path.join(root, "P/a.txt"), "utf8")).toBe("alt");
  });

  it("zeigt Kunden keine alten Fassungen", async () => {
    await put("a.txt", "alt");
    await put("a.txt", "neu", true);
    expect((await storage.listRecursive("P", "")).map((f) => f.path)).toEqual(["a.txt"]);
  });

  it("gibt gleichnamigen Projekten nie denselben Ordner", async () => {
    await writeFile(path.join(root, "x"), "");
    const made = await Promise.all(Array.from({ length: 5 }, () => storage.createProjectFolder("K", "Kino", ["Fotos"])));
    expect([...made].sort()).toEqual(["K/Kino", "K/Kino (2)", "K/Kino (3)", "K/Kino (4)", "K/Kino (5)"]);
  });
});

const url = process.env.TEST_DATABASE_URL;
describe.skipIf(!url)("Abgebrochene Datenbankverbindung", () => {
  it("beendet den Server nicht und die nächste Abfrage klappt wieder", async () => {
    const [db, admin] = [createDb(url!), createDb(url!)];
    try {
      const pid = async (q: { query: typeof db.query }) => (await q.query("SELECT pg_backend_pid() AS pid")).rows[0].pid as number;
      const kill = (p: number) => admin.query("SELECT pg_terminate_backend($1)", [p]);
      // ruhende Verbindung
      await kill(await pid(db));
      await new Promise((r) => setTimeout(r, 100));
      expect((await db.query("SELECT 1 AS n")).rows[0].n).toBe(1);
      // mitten in einer Transaktion, während gerade keine Abfrage läuft
      await expect(tx(db, async (c) => {
        await kill((await c.query("SELECT pg_backend_pid() AS pid")).rows[0].pid);
        await new Promise((r) => setTimeout(r, 100));
        await c.query("SELECT 1");
      })).rejects.toThrow();
      expect((await db.query("SELECT 1 AS n")).rows[0].n).toBe(1);
    } finally {
      await db.end();
      await admin.end();
    }
  });
});
