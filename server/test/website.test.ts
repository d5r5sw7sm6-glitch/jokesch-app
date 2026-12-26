import { mkdtemp, readdir, readFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { createDb } from "../src/db.js";
import type { Mail } from "../src/mail.js";
import { Storage } from "../src/storage.js";

// Diese Route braucht keine Datenbank
const db = createDb("postgres://invalid");
const ORIGIN = "https://jokesch.de";
const pdf = Buffer.from("%PDF-1.4 Test").toString("base64");
const jpg = Buffer.from([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]).toString("base64");
const ok = { name: "Erika Muster", kontakt: "erika@example.org", buero: "Büro Muster", projekt: "Umbau\nKino <im> Keller", plan: pdf };
let root: string;
let sent: Mail[];
let failMail: boolean;
let app: ReturnType<typeof buildApp>;

const build = (mailTo?: string) => buildApp({
  db,
  storage: new Storage(root),
  config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined, WEBSITE_MAIL_TO: mailTo, WEBSITE_ORIGINS: [ORIGIN] },
  mailer: { send: async (m) => { if (failMail) throw new Error("Postfach voll"); sent.push(m); } },
});
const post = (payload: unknown, headers: Record<string, string> = {}) =>
  app.inject({ method: "POST", url: "/api/website/plan", headers: { origin: ORIGIN, ...headers }, payload: payload as object });
const folders = () => readdir(path.join(root, "Daten", "Website-Anfragen")).catch(() => [] as string[]);

describe("Pläne von der Website", () => {
  beforeEach(async () => {
    root = await mkdtemp(path.join(tmpdir(), "jokesch-web-"));
    sent = [];
    failMail = false;
    app = build("plan@example.org");
  });
  afterEach(async () => {
    await app.close();
    await rm(root, { recursive: true, force: true });
  });

  it("speichert Plan und Angaben und schickt eine E-Mail", async () => {
    const res = await post({ ...ok, plan: jpg, planMarkiert: jpg, markierungen: [{ art: "Musik", x: 10, y: 20 }, { art: "Musik", x: 1, y: 2 }] });
    expect(res.statusCode).toBe(201);
    expect(res.headers["access-control-allow-origin"]).toBe(ORIGIN);
    const [folder] = await folders();
    expect(folder).toMatch(/^\d{4}-\d\d-\d\d \d\d\.\d\d Büro Muster$/);
    const dir = path.join(root, "Daten", "Website-Anfragen", folder!);
    expect((await readdir(dir)).sort()).toEqual(["Angaben.txt", "Plan mit Markierungen.jpg", "Plan.jpg"]);
    expect(await readFile(path.join(dir, "Angaben.txt"), "utf8")).toContain("Markiert: 2 × Musik");
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({ to: "plan@example.org", replyTo: "erika@example.org", subject: "Neuer Plan von Büro Muster" });
    expect(sent[0]!.attachments).toHaveLength(2);
    expect(sent[0]!.html).toContain("Kino &lt;im&gt; Keller");
  });

  it("behält den Plan, auch wenn die E-Mail scheitert", async () => {
    failMail = true;
    expect((await post({ ...ok, kontakt: "0211 123456" })).statusCode).toBe(201);
    expect(await folders()).toHaveLength(1);
  });

  it("lässt Namen nicht aus dem Ordner heraus", async () => {
    expect((await post({ ...ok, buero: "../../../weg" })).statusCode).toBe(201);
    expect(await readdir(root)).toEqual(["Daten"]);
    expect(await folders()).toHaveLength(1);
  });

  it("lehnt fremde Seiten, falsche Dateien und fehlende Angaben ab", async () => {
    expect((await post(ok, { origin: "https://example.com" })).statusCode).toBe(403);
    expect((await post({ ...ok, plan: Buffer.from("<html>").toString("base64") })).statusCode).toBe(415);
    expect((await post({ ...ok, name: " " })).statusCode).toBe(400);
    expect((await post({ ...ok, webseite: "https://spam.example" })).statusCode).toBe(201);
    expect(await folders()).toEqual([]);
    expect(sent).toEqual([]);
  });

  it("nimmt große Pläne an, aber hängt sie nicht an die E-Mail", async () => {
    const big = Buffer.concat([Buffer.from("%PDF-"), Buffer.alloc(12 * 1024 * 1024)]);
    expect((await post({ ...ok, plan: big.toString("base64") })).statusCode).toBe(201);
    expect(sent[0]!.attachments).toHaveLength(0);
    expect(sent[0]!.text).toContain("zu groß für eine E-Mail");
    const tooBig = Buffer.concat([Buffer.from("%PDF-"), Buffer.alloc(20 * 1024 * 1024)]);
    expect((await post({ ...ok, plan: tooBig.toString("base64") })).statusCode).toBe(413);
  });

  it("bremst je Adresse", async () => {
    for (let i = 0; i < 5; i++) expect((await post(ok)).statusCode).toBe(201);
    expect((await post(ok)).statusCode).toBe(429);
    expect((await post(ok, { "x-forwarded-for": "198.51.100.4" })).statusCode).toBe(201);
  });

  it("erlaubt der Website die Vorabfrage und ist ohne Empfänger aus", async () => {
    const options = () => app.inject({ method: "OPTIONS", url: "/api/website/plan", headers: { origin: ORIGIN } });
    expect((await options()).statusCode).toBe(204);
    await app.close();
    app = build();
    expect((await options()).statusCode).toBe(403);
    expect((await post(ok)).statusCode).toBe(403);
  });
});
