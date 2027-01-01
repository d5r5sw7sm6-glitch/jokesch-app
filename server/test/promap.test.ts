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
    // Wer das Passwort gesetzt hat, ist hier nicht bekannt: Mit dem neuen Recht ist eine neue Anmeldung nötig
    expect((await put("max", meta, "{}")).statusCode).toBe(401);
    tokens.max = await createSession(db, ids.max!);
    expect((await put("max", meta, "{}")).statusCode).toBe(200);

    // Ein Admin ohne das Recht bekommt es nicht über ein Konto, dessen Passwort er gesetzt hat
    await give("boss", "max", false);
    await call("admin2", "POST", `/users/${ids.max}/password`, { password: "von-admin2" });
    expect((await give("boss", "max", true)).statusCode).toBe(409);
    await call("boss", "POST", `/users/${ids.max}/password`, { password: "von-boss-1" });
    expect((await give("boss", "max", true)).statusCode).toBe(200);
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

  const visibility = (user: string, id: string, visible: unknown, more: object = {}) =>
    call(user, "PUT", `/promap/journals/${id}/visibility`, { visible, ...more });
  const search = async (q: string) => (await call("max", "GET", `/promap/search?q=${encodeURIComponent(q)}`)).json();
  const page = (id: string, name: string) => `${id}/seiten/${S}/${name}`;
  const journal = (title: string, more: object = {}) => JSON.stringify({ title, pageOrder: [S.toLowerCase()], ...more });

  it("zeigt Mappen mit Häkchen in der Projektliste, bis es wieder ausgeht", async () => {
    const contact = { name: "Familie Beispiel", street: "Musterweg 1", zip: "40545", city: "Düsseldorf" };
    await put("boss", meta, journal("Heimkino", { contact, hiwCustomerNo: 4711 }));
    await put("boss", page(M, "vorschau.png"), "bild");
    await put("boss", `${M2}/mappe.json`, journal("Alt", { archived: true }));
    expect((await call("max", "GET", "/promap/shown")).json()).toEqual([]);
    for (const user of ["admin2", "max"]) expect((await visibility(user, M, true)).statusCode).toBe(403);
    expect((await visibility("boss", M, "ja")).statusCode).toBe(400);
    expect((await visibility("boss", "kaputt", true)).statusCode).toBe(400);
    for (const id of [M.toLowerCase(), M, M2]) expect((await visibility("boss", id, true)).statusCode).toBe(200);
    expect((await call("max", "GET", "/promap/visible")).json()).toEqual([M, M2]);
    const shown = (await call("max", "GET", "/promap/shown")).json();
    expect(shown).toMatchObject([{
      id: M, title: "Heimkino", customerName: "Familie Beispiel", address: "Musterweg 1, 40545 Düsseldorf", hiwCustomerNo: 4711,
      projectId: null, pages: [{ number: 1, path: page(M, "vorschau.png"), size: 4, hit: false }],
    }]);
    expect((await get("max", shown[0].pages[0].path)).body).toBe("bild");
    expect((await visibility("boss", M, false)).json()).toEqual({ id: M, visible: false, projectId: null });
    expect((await call("max", "GET", "/promap/shown")).json()).toEqual([]);
    expect((await get("max", meta)).statusCode).toBe(200);
    // Gelöschte Mappen kommen nach dem Wiederherstellen ohne Häkchen zurück
    await call("boss", "DELETE", `/promap/journals/${M2}`);
    expect((await call("max", "GET", "/promap/visible")).json()).toEqual([]);
  });

  it("ordnet eine Mappe einem Projekt zu: nur dessen Mitglieder sehen sie, bis es archiviert wird", async () => {
    const customer = (await db.query("INSERT INTO customers (name) VALUES ('Beispiel GmbH') RETURNING id")).rows[0].id;
    const created = await call("boss", "POST", "/projects", { customerId: customer, name: "Umbau" });
    const projectId = created.json().id as string;
    await put("boss", meta, journal("Heimkino"));
    await visibility("boss", M, true);
    expect((await visibility("boss", M, true, { projectId })).json()).toEqual({ id: M, visible: true, projectId });
    // Ein erneutes Häkchen aus ProMap ohne Projekt lässt die Zuordnung stehen
    expect((await visibility("boss", M, true)).json().projectId).toBe(projectId);

    const shown = async (user: string) => (await call(user, "GET", "/promap/shown")).json();
    expect(await shown("boss")).toMatchObject([{ id: M, projectId }]);
    expect(await shown("max")).toEqual([]);
    expect((await search("heimkino")).journals).toEqual([]);
    await call("boss", "PUT", `/projects/${projectId}/members`, { allMembers: false, memberIds: [ids.max] });
    expect(await shown("max")).toMatchObject([{ id: M, projectId }]);
    expect((await search("heimkino")).journals).toHaveLength(1);

    expect((await visibility("boss", M, true, { projectId: null })).json().projectId).toBeNull();
    expect((await visibility("boss", M, true, { projectId: ids.max })).statusCode).toBe(404);
    expect((await visibility("boss", M, true, { projectId: "x" })).statusCode).toBe(400);
    await visibility("boss", M, true, { projectId });
    expect((await call("boss", "POST", `/projects/${projectId}/archive`)).statusCode).toBe(200);
    expect(await shown("boss")).toEqual([]);
    expect((await call("max", "GET", "/promap/visible")).json()).toEqual([]);
    expect((await visibility("boss", M, true, { projectId })).statusCode).toBe(404);
  });

  it("findet Mappen mit Häkchen nach Angaben und Text auf den Seiten", async () => {
    await put("boss", meta, journal("Küche Müller", { contact: { name: "Ingrid Müller", city: "Neuss" }, hiwCustomerNo: 4711 }));
    await put("boss", page(M, "vorschau.png"), "bild");
    await put("boss", page(M, "erkannt.txt"), "Lautsprecher über der Theke, 100% leise");
    await put("boss", `${M2}/mappe.json`, journal("Müller Altbau", { archived: true }));
    const titles = async (q: string) => (await search(q)).journals.map((j: { title: string }) => j.title);
    // Ohne Häkchen und in ProMap archiviert: nicht zu finden
    await visibility("boss", M2, true);
    expect(await titles("muller")).toEqual([]);
    await visibility("boss", M, true);
    expect(await titles("muller")).toEqual(["Küche Müller"]);
    for (const q of ["MÜLLER theke", "4711", "neuss", "100%"]) expect(await titles(q), q).toEqual(["Küche Müller"]);
    for (const q of ["theke altbau", "%%", "pageorder"]) expect(await titles(q), q).toEqual([]);
    expect((await search("müller theke")).journals[0].pages[0].hit).toBe(true);
    expect((await search("müller")).journals[0].pages[0].hit).toBe(false);
    expect((await call("max", "GET", "/promap/search?q=a")).statusCode).toBe(400);
    // Text geändert oder gelöscht: sofort nicht mehr zu finden
    await put("boss", page(M, "erkannt.txt"), "leer");
    expect(await titles("theke")).toEqual([]);
    await call("boss", "DELETE", `/promap/journals/${M}`);
    expect(await titles("neuss")).toEqual([]);
  });

  it("trägt den Suchtext für schon vorhandene Mappen nach", async () => {
    await put("boss", meta, journal("Bestand"));
    await visibility("boss", M, true);
    await put("boss", page(M, "erkannt.txt"), "Verstärker");
    await db.query("UPDATE promap_files SET search = NULL");
    expect((await search("bestand")).journals).toEqual([]);
    expect(await store.indexMissing()).toEqual({ indexed: 2, failed: 0 });
    expect((await search("bestand verstarker")).journals).toHaveLength(1);
    expect(await store.indexMissing()).toEqual({ indexed: 0, failed: 0 });
  });

  it("kommt mit unerwarteten Angaben in mappe.json zurecht", async () => {
    await put("boss", meta, JSON.stringify({ title: 5, contact: "x", pageOrder: {}, hiwCustomerNo: "abc" }));
    await visibility("boss", M, true);
    expect((await call("max", "GET", "/promap/shown")).json()).toMatchObject([{ title: "5", customerName: "", hiwCustomerNo: null, pages: [] }]);
    await put("boss", page(M, "erkannt.txt"), Buffer.from([0x61, 0x62, 0x00, 0xff, 0x63]));
    expect((await search("ab")).journals).toHaveLength(1);
  });

  it("sperrt den Ordner für andere und hält ihn von Kundenordnern frei", async () => {
    await mkdir(path.join(root, "ProMap"), { recursive: true, mode: 0o777 });
    await store.init();
    expect((await stat(path.join(root, "ProMap"))).mode & 0o777).toBe(0o700);
    expect(await new Storage(root).createProjectFolder("ProMap", "Test", [])).toBe("ProMap (Kunde)/Test");
  });
});
