import { randomUUID } from "node:crypto";
import { mkdtemp, readdir, readFile, rm, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import type { AddressInfo } from "node:net";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { createDb } from "../src/db.js";
import type { Mail } from "../src/mail.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";
import { termsFromWebsite } from "../src/terms.js";

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");
const pdf = Buffer.from("%PDF-1.7 Lieferschein");
const agb = Buffer.from("%PDF-1.7 AGB");
const tokens: Record<string, string> = {};
let app: ReturnType<typeof buildApp>;
let root: string;
let mails: Mail[];
let refuse: string | null;
let terms: Buffer | null;

const call = (user: string, method: string, p: string, payload?: unknown) =>
  app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });
const upload = (user: string, id: string, query = "", body = pdf) =>
  app.inject({
    method: "PUT", url: `/api/delivery-notes/${id}/pdf${query}`, payload: body,
    headers: { authorization: `Bearer ${tokens[user]}`, "content-type": "application/octet-stream" },
  });

it("lädt die AGB von der Website und nimmt bei Störung die letzte Fassung", async () => {
  let answer: { status: number; body: Buffer } = { status: 200, body: Buffer.from("<html>") };
  const web = createServer((_req, res) => { res.statusCode = answer.status; res.end(answer.body); });
  await new Promise<void>((ok) => web.listen(0, "127.0.0.1", ok));
  const warnings: string[] = [];
  const load = termsFromWebsite(`http://127.0.0.1:${(web.address() as AddressInfo).port}/`, (m) => warnings.push(m));
  try {
    expect(await load()).toBeNull();
    answer = { status: 200, body: agb };
    expect(await load()).toEqual(agb);
    answer = { status: 500, body: Buffer.from("") };
    expect(await load()).toEqual(agb);
    expect(warnings).toEqual(["AGB nicht geladen: keine PDF-Datei"]);
  } finally {
    web.close();
  }
});

describe.skipIf(!url)("Lieferscheine", () => {
  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    mails = [];
    refuse = null;
    terms = agb;
    app = buildApp({
      db, storage: new Storage(root), config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined },
      mailer: { send: async (m) => { if (m.to === refuse) throw new Error("Postfach unbekannt"); mails.push(m); } },
      terms: async () => terms,
      hiw: { search: async () => [], articles: async () => [{ name: "Sonos Port", unit: "Stk" }, { name: "HDMI-Kabel", unit: "Stk" }] },
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    const login = async (username: string) =>
      (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password: `${username}-passwort` } })).json().token;
    tokens.chef = await login("chef");
    for (const u of ["max", "tom"]) {
      await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), password: `${u}-passwort` });
      tokens[u] = await login(u);
    }
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  const draft = async (user: string, customerName = "Familie Beispiel") => {
    const id = randomUUID();
    const r = await call(user, "PUT", `/delivery-notes/${id}`, { customerName, data: { arbeiten: ["TV montiert"] } });
    expect(r.statusCode).toBe(200);
    return id;
  };
  const finished = async (user: string, query = "?signedBy=Anna%20Beispiel") => {
    const id = await draft(user);
    await call(user, "POST", `/delivery-notes/${id}/number`);
    expect((await upload(user, id, query)).statusCode).toBe(200);
    return id;
  };

  /** Abgeschlossener Lieferschein mit diesem Inhalt */
  const finishedWith = async (user: string, data: object) => {
    const id = randomUUID();
    await call(user, "PUT", `/delivery-notes/${id}`, { customerName: "Familie Beispiel", data });
    const { number } = (await call(user, "POST", `/delivery-notes/${id}/number`)).json();
    expect((await upload(user, id)).statusCode).toBe(200);
    return { id, number };
  };

  it("schlägt Häufiges und Neues vor, Einmaliges nur dem Ersteller", async () => {
    const first = await finishedWith("max", {
      products: [{ name: "HDMI-Kabel", unit: "Stk" }, { name: "Koaxkabel", unit: "m" }, { name: "hdmi-kabel" }, { name: " " }],
      works: [{ text: "TV montiert" }, { text: "Bei Familie Beispiel im Keller" }],
    });
    await db.query("UPDATE delivery_notes SET finished_at = now() - interval '100 days' WHERE id = $1", [first.id]);
    await finishedWith("tom", { products: [{ name: "HDMI-Kabel" }, { name: "Dose" }], works: [{ text: "tv  montiert" }] });
    await finishedWith("tom", { products: "kaputt" });
    const draftId = randomUUID();
    await call("tom", "PUT", `/delivery-notes/${draftId}`, { customerName: "A", data: { products: [{ name: "Nur Entwurf" }] } });

    expect((await call("tom", "GET", "/delivery-notes/suggestions")).json()).toEqual({
      products: [{ name: "HDMI-Kabel", unit: "Stk" }, { name: "Dose", unit: "Stk" }, { name: "Sonos Port", unit: "Stk" }],
      works: ["tv montiert"],
    });
    const max = (await call("max", "GET", "/delivery-notes/suggestions")).json();
    expect(max.products.map((p: { name: string }) => p.name)).toEqual(["HDMI-Kabel", "Koaxkabel", "Sonos Port"]);
    expect(max.products[1].unit).toBe("m");
    expect(max.works).toEqual(["tv montiert", "Bei Familie Beispiel im Keller"]);
  });

  it("zeigt, was von einem Auftrag schon auf Lieferscheinen steht", async () => {
    const order = (auftragsnr: number, pos: number) => ({ auftragsnr, pos });
    const done = await finishedWith("max", { products: [
      { name: "Port", amount: 2, order: order(70001, 1) }, { name: "Port", amount: 1.5, order: order(70001, 1) },
      { name: "Dose", amount: 1, order: order(70002, 4) }, { name: "Ohne Auftrag", amount: 9 },
    ] });
    const id = randomUUID();
    await call("max", "PUT", `/delivery-notes/${id}`, { customerName: "A", data: { products: [{ name: "Port", amount: 1, order: order(70001, 1) }] } });

    const inNote = { auftragsnr: 70001, pos: 1, menge: 3.5, noteId: done.id, number: done.number };
    expect((await call("tom", "GET", "/delivery-notes/orders?nr=70001")).json()).toEqual([inNote]);
    expect((await call("max", "GET", "/delivery-notes/orders?nr=70001,1")).json()).toEqual([inNote, { ...inNote, menge: 1, noteId: id, number: null }]);
    expect((await call("max", "GET", "/delivery-notes/orders?nr=70002,70001")).json()).toHaveLength(3);
    expect((await call("max", "GET", "/delivery-notes/orders?nr=abc")).statusCode).toBe(400);
  });

  it("sichert Entwürfe nur für den Ersteller", async () => {
    const id = await draft("max");
    expect((await call("max", "PUT", `/delivery-notes/${id}`, { customerName: "Neu", data: { arbeiten: [] } })).json()).toMatchObject({ status: "entwurf", number: null });
    expect((await call("max", "GET", `/delivery-notes/${id}`)).json()).toMatchObject({ customerName: "Neu", data: { arbeiten: [] } });
    for (const u of ["tom", "chef"]) {
      expect((await call(u, "GET", "/delivery-notes")).json()).toEqual([]);
      expect((await call(u, "GET", `/delivery-notes/${id}`)).statusCode).toBe(404);
      expect((await call(u, "PUT", `/delivery-notes/${id}`, { customerName: "Fremd", data: {} })).statusCode).toBe(404);
      expect((await call(u, "POST", `/delivery-notes/${id}/number`)).statusCode).toBe(404);
      expect((await upload(u, id)).statusCode).toBe(404);
      expect((await call(u, "DELETE", `/delivery-notes/${id}`)).statusCode).toBe(404);
    }
    expect((await call("max", "PUT", `/delivery-notes/${id}`, { customerName: " ", data: {} })).statusCode).toBe(400);
    expect((await call("max", "PUT", "/delivery-notes/quatsch", { customerName: "A", data: {} })).statusCode).toBe(404);
    expect((await call("max", "DELETE", `/delivery-notes/${id}`)).statusCode).toBe(200);
    expect((await call("max", "GET", "/delivery-notes")).json()).toEqual([]);
  });

  it("vergibt fortlaufende Nummern, auch gleichzeitig, und je Lieferschein nur eine", async () => {
    const ids = await Promise.all(["max", "tom", "max"].map((u) => draft(u)));
    const users = ["max", "tom", "max"];
    const numbers = await Promise.all(ids.map(async (id, i) => (await call(users[i]!, "POST", `/delivery-notes/${id}/number`)).json().number as string));
    const year = new Date().getFullYear();
    expect([...numbers].sort()).toEqual([1, 2, 3].map((n) => `LS-${year}-000${n}`));
    expect((await call("max", "POST", `/delivery-notes/${ids[0]}/number`)).json().number).toBe(numbers[0]);
  });

  it("legt das PDF ab und sperrt den Lieferschein", async () => {
    const id = await draft("max", "Muster / Söhne");
    expect((await upload("max", id)).statusCode).toBe(409);
    const { number } = (await call("max", "POST", `/delivery-notes/${id}/number`)).json();
    expect((await upload("max", id, "", Buffer.from("kein PDF"))).statusCode).toBe(400);
    const r = await upload("max", id, "?signedBy=Anna%20Beispiel");
    expect(r.json()).toMatchObject({ status: "fertig", number, signedBy: "Anna Beispiel", projectId: null, filePath: `Lieferscheine/${number} Muster Söhne.pdf` });
    expect(await readFile(path.join(root, "Daten/Lieferscheine", `${number} Muster Söhne.pdf`))).toEqual(pdf);

    // Antwort verloren, App schickt noch einmal: nichts doppelt, nichts überschrieben
    expect((await upload("max", id, "?signedBy=Anderer", Buffer.from("%PDF-1.7 anders"))).json().signedBy).toBe("Anna Beispiel");
    expect(await readdir(path.join(root, "Daten/Lieferscheine"))).toHaveLength(1);
    expect((await call("max", "PUT", `/delivery-notes/${id}`, { customerName: "Neu", data: {} })).statusCode).toBe(409);
    expect((await call("max", "DELETE", `/delivery-notes/${id}`)).statusCode).toBe(409);

    // Fertige sieht das Büro, Kollegen nicht
    expect((await call("chef", "GET", "/delivery-notes")).json()).toMatchObject([{ id, createdByName: "MAX" }]);
    expect((await call("tom", "GET", "/delivery-notes")).json()).toEqual([]);
    const file = await call("chef", "GET", `/delivery-notes/${id}/pdf`);
    expect([file.headers["content-type"], file.rawPayload]).toEqual(["application/pdf", pdf]);
    expect((await call("tom", "GET", `/delivery-notes/${id}/pdf`)).statusCode).toBe(404);
  });

  it("legt das PDF im Projektordner ab, nur in sichtbaren und aktiven Projekten", async () => {
    const customer = (await call("chef", "POST", "/customers", { name: "Haus K" })).json();
    const project = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Heimkino" })).json();
    const id = await draft("max");
    await call("max", "POST", `/delivery-notes/${id}/number`);
    expect((await upload("max", id, `?projectId=${project.id}`)).statusCode).toBe(404);
    const max = (await call("max", "GET", "/me")).json().id;
    await call("chef", "PUT", `/projects/${project.id}/members`, { allMembers: false, memberIds: [max] });
    expect((await upload("max", id, `?projectId=${project.id}`)).json()).toMatchObject({ projectId: project.id, signedBy: null });
    expect(await readdir(path.join(root, "Haus K/Heimkino/Lieferscheine"))).toHaveLength(1);

    // auch nach dem Archivieren noch zu öffnen, aber kein neuer hinein
    await call("chef", "POST", `/projects/${project.id}/archive`);
    expect((await call("max", "GET", `/delivery-notes/${id}/pdf`)).statusCode).toBe(200);
    const next = await draft("max");
    await call("max", "POST", `/delivery-notes/${next}/number`);
    expect((await upload("max", next, `?projectId=${project.id}`)).statusCode).toBe(409);
  });

  it("verschickt an Kunde und Büro, die AGB nur auf Wunsch und nur an den Kunden", async () => {
    const id = await finished("max");
    const send = async (body: object, user = "max") => (await call(user, "POST", `/delivery-notes/${id}/send`, body));
    expect((await send({ customerEmail: "anna@example.com", office: true, withTerms: true })).json()).toMatchObject({
      sent: [{ to: "anna@example.com", terms: true }, { to: "info@jokesch.de", terms: false }], failed: [], termsMissing: false,
    });
    const [customer, office] = mails;
    expect(customer!.attachments!.map((a) => [a.filename, a.content])).toEqual([
      [expect.stringMatching(/^Lieferschein LS-\d{4}-0001\.pdf$/), pdf], ["AGB Jokesch GmbH.pdf", agb]]);
    expect(customer).toMatchObject({ replyTo: "info@jokesch.de", fromName: "Jokesch GmbH" });
    expect(customer!.text).toContain("AGB: https://jokesch.de/");
    expect(office!.attachments).toHaveLength(1);
    expect(office!.text).toContain("Unterschrieben von Anna Beispiel");

    await send({ customerEmail: "anna@example.com" });
    expect(mails[2]!.attachments).toHaveLength(1);

    // AGB nicht zu bekommen: Der Lieferschein geht trotzdem raus, die App erfährt es
    terms = null;
    expect((await send({ customerEmail: "anna@example.com", withTerms: true })).json()).toMatchObject({ sent: [{ terms: false }], termsMissing: true });

    refuse = "falsch@example.com";
    expect((await send({ customerEmail: refuse, office: true })).json()).toMatchObject({
      sent: [{ to: "info@jokesch.de" }], failed: [{ to: refuse, error: "Postfach unbekannt" }],
    });
    expect((await call("max", "GET", `/delivery-notes/${id}`)).json().mails).toHaveLength(5);

    expect((await send({})).statusCode).toBe(400);
    expect((await send({ customerEmail: "keine-adresse" })).statusCode).toBe(400);
    expect((await send({ office: true }, "tom")).statusCode).toBe(404);
  });

  const file = (user: string, method: string, area: string, p: string, query = "") => app.inject({
    method: method as "PUT", url: `/api${area}/files?path=${encodeURIComponent(p)}${query}`,
    headers: { authorization: `Bearer ${tokens[user]}`, ...(method === "PUT" && { "content-type": "application/octet-stream" }) },
    payload: method === "PUT" ? Buffer.from("%PDF-1.7 anders") : undefined,
  });

  it("schützt abgeschlossene Lieferscheine vor Ersetzen und Löschen", async () => {
    const customer = (await call("chef", "POST", "/customers", { name: "Haus K" })).json();
    const project = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Heimkino" })).json();
    await call("chef", "PUT", `/projects/${project.id}/members`, { allMembers: true, memberIds: [] });
    for (const [area, query] of [["/daten", ""], [`/projects/${project.id}`, `?projectId=${project.id}`]] as const) {
      const id = await finished("max", query);
      const p = (await call("max", "GET", `/delivery-notes/${id}`)).json().filePath as string;
      for (const name of [p, p.toUpperCase(), `./${p}`, p.normalize("NFD")]) {
        expect([name, (await file("tom", "PUT", area, name, "&replace=1")).statusCode]).toEqual([name, 409]);
      }
      expect((await file("chef", "DELETE", area, p)).statusCode).toBe(409);
      expect((await file("chef", "DELETE", area, "Lieferscheine")).statusCode).toBe(409);
      expect((await call("max", "GET", `/delivery-notes/${id}/pdf`)).rawPayload).toEqual(pdf);
      // daneben ablegen, ersetzen und löschen geht weiter
      expect((await file("tom", "PUT", area, p)).json().path).toMatch(/ \(2\)\.pdf$/);
      expect((await file("tom", "PUT", area, p.replace(".pdf", " (2).pdf"), "&replace=1")).statusCode).toBe(201);
      expect((await file("chef", "DELETE", area, p.replace(".pdf", " (2).pdf"))).statusCode).toBe(200);
    }
  });

  it("zeigt und verschickt kein nachträglich verändertes PDF", async () => {
    const id = await finished("max");
    const { filePath } = (await call("max", "GET", `/delivery-notes/${id}`)).json();
    const full = path.join(root, "Daten", filePath);
    await writeFile(full, "%PDF-1.7 über das Netzlaufwerk geändert");
    expect((await call("max", "GET", `/delivery-notes/${id}/pdf`)).statusCode).toBe(409);
    expect((await call("max", "POST", `/delivery-notes/${id}/send`, { office: true })).statusCode).toBe(409);
    expect(mails).toEqual([]);
    // Vor der Prüfsumme abgeschlossene Lieferscheine bleiben lesbar
    await db.query("UPDATE delivery_notes SET file_sha256 = NULL WHERE id = $1", [id]);
    expect((await call("max", "GET", `/delivery-notes/${id}/pdf`)).statusCode).toBe(200);
    await db.query("UPDATE delivery_notes SET file_sha256 = encode(sha256($2), 'hex') WHERE id = $1", [id, pdf]);
    await writeFile(full, pdf);
    expect((await call("max", "GET", `/delivery-notes/${id}/pdf`)).rawPayload).toEqual(pdf);
  });

  it("verschickt keinen Entwurf", async () => {
    const id = await draft("max");
    expect((await call("max", "POST", `/delivery-notes/${id}/send`, { office: true })).statusCode).toBe(409);
    expect(mails).toEqual([]);
  });
});
