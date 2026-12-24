import { createHash } from "node:crypto";
import { mkdir, mkdtemp, readdir, readFile, rm, stat, utimes, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { createSession } from "../src/auth.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { PROMAP_MAX_BYTES, promapPath, ProMapStore } from "../src/promap.js";
import { Storage } from "../src/storage.js";

const M = "0B7E3C52-6A41-4E0E-9A35-3D2F6C1B8A01";
const M2 = "1B7E3C52-6A41-4E0E-9A35-3D2F6C1B8A02";
const S = "2B7E3C52-6A41-4E0E-9A35-3D2F6C1B8A03";
const meta = `${M}/mappe.json`;
const drawing = `${M}/seiten/${S}/zeichnung.pkdrawing`;
const sha = (s: string) => createHash("sha256").update(s).digest("hex");

describe("Pfade für ProMap", () => {
  it("erlaubt nur Dateien einer Mappe", () => {
    for (const ok of [meta, drawing, `${M}/seiten/${S}/fotos/${S}.jpg`]) expect(promapPath(ok).path).toBe(ok);
    expect(promapPath(meta.replace(M, M.toLowerCase())).path).toBe(meta);
    for (const bad of [
      undefined, "", "mappe.json", `../${meta}`, `/${meta}`, `${M}/../${meta}`, `${M}/seiten/${S}/fotos/../seite.json`,
      `${M}/seiten/${S}/fotos/..jpg`, `${M}/seiten/${S}/fotos/a/b.jpg`, `${M}/seiten/${S}/fotos/a.exe`, `${meta}\n`, `${meta}\0`,
      `${M}/anderes.txt`, `_Papierkorb/2026-12-24/${meta}`, M, `${M}\\mappe.json`,
    ]) expect(() => promapPath(bad), String(bad)).toThrow("Ungültiger Pfad");
  });
});

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");

describe.skipIf(!url)("ProMap", () => {
  let app: ReturnType<typeof buildApp>;
  let root: string;
  let store: ProMapStore;
  const tokens: Record<string, string> = {};
  const ids: Record<string, string> = {};

  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "promap-"));
    store = new ProMapStore(db, root);
    await store.init();
    app = buildApp({ db, storage: new Storage(root), config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: "" } });
    for (const [name, role, edit] of [["boss", "admin", true], ["admin2", "admin", false], ["max", "mitarbeiter", false]] as const) {
      ids[name] = (await db.query(
        "INSERT INTO users (username, display_name, role, can_edit_promap) VALUES ($1, $1, $2, $3) RETURNING id", [name, role, edit])).rows[0].id;
      tokens[name] = await createSession(db, ids[name]!);
    }
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  const call = (user: string, method: string, route: string, payload?: unknown, headers: Record<string, string> = {}) =>
    app.inject({
      method: method as "GET", url: `/api${route}`, payload: payload as object,
      headers: { authorization: `Bearer ${tokens[user]}`, ...headers },
    });
  const file = (p: string) => `/promap/files?path=${encodeURIComponent(p)}`;
  const put = (user: string, p: string, body: string | Buffer, match?: string) =>
    call(user, "PUT", file(p), body, { "content-type": "application/octet-stream", ...(match ? { "if-match": match } : {}) });
  const get = (user: string, p: string) => call(user, "GET", `/promap/files/content?path=${encodeURIComponent(p)}`);
  const changes = async (since?: string) =>
    (await call("max", "GET", `/promap/changes${since ? `?since=${encodeURIComponent(since)}` : ""}`)).json();
  const inFolder = async (sub: string) =>
    (await readdir(path.join(root, "ProMap", sub), { recursive: true, withFileTypes: true }).catch(() => []))
      .filter((e) => e.isFile()).map((e) => path.relative(path.join(root, "ProMap", sub), path.join(e.parentPath, e.name)));

  it("lässt alle ansehen, aber nur mit dem Recht ändern, auch Admins", async () => {
    expect((await app.inject({ method: "GET", url: "/api/promap/journals" })).statusCode).toBe(401);
    expect((await put("boss", meta, '{"title":"Bad"}')).statusCode).toBe(200);
    for (const user of ["admin2", "max"]) {
      expect((await call(user, "GET", "/promap/me")).json()).toEqual({ canEdit: false });
      expect((await call(user, "GET", "/promap/journals")).json()).toEqual([{ title: "Bad" }]);
      expect((await get(user, meta)).body).toBe('{"title":"Bad"}');
      expect((await put(user, meta, "{}")).statusCode).toBe(403);
      expect((await call(user, "DELETE", file(meta))).statusCode).toBe(403);
      expect((await call(user, "DELETE", `/promap/journals/${M}`)).statusCode).toBe(403);
    }
    expect((await call("boss", "GET", "/promap/me")).json()).toEqual({ canEdit: true });
    expect((await get("max", meta)).body).toBe('{"title":"Bad"}');
  });

  it("gibt das Recht nur weiter, wer es selbst hat", async () => {
    const give = (by: string, to: string, on: boolean) => call(by, "PATCH", `/users/${ids[to]}`, { canEditProMap: on });
    expect((await give("admin2", "admin2", true)).statusCode).toBe(403);
    expect((await give("admin2", "boss", false)).statusCode).toBe(403);
    expect((await call("admin2", "PATCH", `/users/${ids.max}`, { canEditProMap: false, displayName: "Max" })).statusCode).toBe(200);
    expect((await call("admin2", "POST", `/users/${ids.boss}/password`, { password: "neues-passwort" })).statusCode).toBe(403);
    expect((await call("boss", "PATCH", `/users/${ids.boss}`, { displayName: "Boss" })).json().canEditProMap).toBe(true);
    expect((await give("boss", "max", true)).json().canEditProMap).toBe(true);
    expect((await put("max", meta, "{}")).statusCode).toBe(200);
  });

  it("überschreibt keine inzwischen geänderte Datei", async () => {
    expect((await put("boss", drawing, "eins", sha("nie da gewesen"))).json()).toMatchObject({ sha256: null });
    const first = await put("boss", drawing, "eins");
    expect(first.json()).toMatchObject({ path: drawing, size: 4, sha256: sha("eins"), deleted: false });
    expect((await put("boss", drawing, "zwei", `"${sha("eins")}"`)).statusCode).toBe(200);
    const conflict = await put("boss", drawing, "drei", sha("eins"));
    expect(conflict.statusCode).toBe(409);
    expect(conflict.json().sha256).toBe(sha("zwei"));
    expect((await get("max", drawing)).body).toBe("zwei");
    // Wiederholung nach verlorener Antwort
    expect((await put("boss", drawing, "zwei", sha("eins"))).statusCode).toBe(200);
    expect((await put("boss", drawing, "drei", "kaputt")).statusCode).toBe(400);
    // Von zwei gleichzeitigen Änderungen an derselben Fassung gewinnt genau eine
    const both = await Promise.all(["a", "b"].map((t) => put("boss", drawing, t, sha("zwei"))));
    expect(both.map((r) => r.statusCode).sort()).toEqual([200, 409]);
    expect(await inFolder("").then((f) => f.filter((n) => n.includes(".upload-")))).toEqual([]);
  });

  it("nimmt nur gültige Inhalte bis 25 MB", async () => {
    expect((await put("boss", meta, "kein json")).statusCode).toBe(400);
    expect((await put("boss", "../boese.json", "{}")).statusCode).toBe(400);
    expect((await call("boss", "PUT", file(meta), { a: 1 })).statusCode).toBe(415);
    expect((await put("boss", drawing, Buffer.alloc(PROMAP_MAX_BYTES + 1))).statusCode).toBe(413);
    // Größer als MAX_UPLOAD_MB der übrigen Uploads
    expect((await put("boss", drawing, Buffer.alloc(PROMAP_MAX_BYTES))).statusCode).toBe(200);
    expect(await inFolder("")).toEqual([drawing]);
  });

  it("meldet Änderungen und gelöschte Dateien seit einem Zeitpunkt", async () => {
    await put("boss", meta, '{"title":"Alt"}');
    await db.query("UPDATE promap_files SET modified = now() - interval '1 hour'");
    const all = await changes();
    expect(all.files).toMatchObject([{ path: meta, size: 15, sha256: sha('{"title":"Alt"}'), deleted: false }]);
    expect((await changes(all.now)).files).toEqual([]);
    await put("boss", drawing, "strich");
    expect((await changes(all.now)).files).toMatchObject([{ path: drawing }]);
    expect((await call("boss", "DELETE", file(drawing))).statusCode).toBe(200);
    expect((await call("boss", "DELETE", file(drawing))).statusCode).toBe(200);
    expect((await changes(all.now)).files).toMatchObject([{ path: drawing, deleted: true }]);
    expect((await changes()).files).toMatchObject([{ path: meta }]);
    expect((await call("max", "GET", "/promap/changes?since=gestern")).statusCode).toBe(400);
    expect((await get("max", drawing)).statusCode).toBe(404);
  });

  it("hebt eine alte Fassung je Datei und Tag auf, Vorschau und Suchtext nicht", async () => {
    const preview = `${M}/seiten/${S}/vorschau.png`;
    for (const t of ["1", "2", "3"]) {
      await put("boss", drawing, t);
      await put("boss", preview, t);
    }
    const old = await inFolder("_Alte Fassungen");
    expect(old).toHaveLength(1);
    expect(old[0]).toMatch(new RegExp(`^\\d{4}-\\d{2}-\\d{2}/${drawing}$`));
    expect(await readFile(path.join(root, "ProMap", "_Alte Fassungen", old[0]!), "utf8")).toBe("1");
    expect((await get("max", drawing)).body).toBe("3");
  });

  it("verschiebt Gelöschtes in den Papierkorb und räumt nach 30 Tagen auf", async () => {
    for (const p of [meta, drawing, `${M2}/mappe.json`]) await put("boss", p, "{}");
    expect((await call("boss", "DELETE", `/promap/journals/${M.toLowerCase()}`)).statusCode).toBe(200);
    expect((await call("max", "GET", "/promap/journals")).json()).toHaveLength(1);
    expect((await changes("2020-01-01T00:00:00Z")).files.filter((f: { deleted: boolean }) => f.deleted)).toHaveLength(2);
    // Dieselbe Mappe noch einmal: Nichts im Papierkorb wird überschrieben
    await put("boss", meta, '{"a":1}');
    await call("boss", "DELETE", `/promap/journals/${M}`);
    expect(await inFolder("_Papierkorb")).toHaveLength(3);
    expect((await call("boss", "DELETE", "/promap/journals/_Papierkorb")).statusCode).toBe(400);

    const days = (n: number) => new Date(Date.now() + n * 86_400_000);
    await store.cleanup(days(29));
    expect(await inFolder("_Papierkorb")).toHaveLength(3);
    const rest = path.join(root, "ProMap", ".upload-rest");
    await writeFile(rest, "x");
    await utimes(rest, days(-2), days(-2));
    await store.cleanup(days(32));
    expect(await inFolder("")).toEqual([`${M2}/mappe.json`]);
  });

  it("sperrt den Ordner für andere und hält ihn von Kundenordnern frei", async () => {
    await mkdir(path.join(root, "ProMap"), { recursive: true, mode: 0o777 });
    await store.init();
    expect((await stat(path.join(root, "ProMap"))).mode & 0o777).toBe(0o700);
    expect(await new Storage(root).createProjectFolder("ProMap", "Test", [])).toBe("ProMap (Kunde)/Test");
  });
});
