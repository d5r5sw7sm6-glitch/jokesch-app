import { createVerify, generateKeyPairSync } from "node:crypto";
import { createServer, type Http2Server } from "node:http2";
import type { AddressInfo } from "node:net";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import type { CalendarEvent, CalendarProvider } from "../src/calendar.js";
import { checkCalendar } from "../src/calendar-watch.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { eventText, News, type NewsItem } from "../src/news.js";
import { ApplePush, type PushMessage } from "../src/push.js";
import { Storage } from "../src/storage.js";

const HOUR = 3600_000;
const inHours = (h: number) => new Date(Date.now() + h * HOUR).toISOString();

function event(id: string, title: string, hours: number, more: Partial<CalendarEvent> = {}): CalendarEvent {
  return {
    id, title, start: inHours(hours), end: inHours(hours + 1), allDay: false, location: null, description: null, createdBy: null,
    createdById: null, hiwNr: null, hiwKategorie: null, colorId: null, origin: "hiw", htmlLink: null, ...more,
  };
}

it("schreibt Termine mit Tag und deutscher Uhrzeit", () => {
  expect(eventText({ title: "Montage", start: "2026-12-22T08:00:00Z", allDay: false })).toBe("Montage, Di., 22.12., 09:00 Uhr");
  expect(eventText({ title: "Urlaub", start: "2026-12-24", allDay: true })).toBe("Urlaub, Do., 24.12.");
});

describe("ApplePush (Apple simuliert)", () => {
  const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
  const pem = privateKey.export({ type: "pkcs8", format: "pem" }).toString();
  let server: Http2Server;
  afterAll(() => { server?.close(); });

  it("meldet sich mit dem Schlüssel an, erkennt abgemeldete Geräte und Fehler", async () => {
    const got: { path: string; headers: Record<string, unknown>; body: unknown }[] = [];
    server = createServer();
    server.on("stream", (stream, headers) => {
      let body = "";
      stream.on("data", (d) => { body += d; });
      stream.on("end", () => {
        const p = String(headers[":path"]);
        got.push({ path: p, headers, body: JSON.parse(body) });
        const [status, reason] = p.endsWith("/weg") ? [410, "Unregistered"] : p.endsWith("/kaputt") ? [403, "InvalidProviderToken"] : [200, ""];
        stream.respond({ ":status": status });
        stream.end(reason ? JSON.stringify({ reason }) : undefined);
      });
    });
    await new Promise<void>((r) => server.listen(0, "127.0.0.1", r));
    const host = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
    const push = new ApplePush({ pem, keyId: "KEY1234567", teamId: "TEAM123456", topic: "de.jokesch.app" }, { live: host, sandbox: "http://127.0.0.1:1" });

    expect(await push.send({ token: "ok", sandbox: false, payload: { aps: { badge: 3 } } })).toBe(true);
    expect(got[0]).toMatchObject({ path: "/3/device/ok", body: { aps: { badge: 3 } }, headers: { "apns-topic": "de.jokesch.app", "apns-push-type": "alert" } });
    const [h, c, sig] = String(got[0].headers.authorization).replace("bearer ", "").split(".");
    expect(JSON.parse(Buffer.from(h, "base64url").toString())).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(JSON.parse(Buffer.from(c, "base64url").toString()).iss).toBe("TEAM123456");
    expect(createVerify("SHA256").update(`${h}.${c}`).verify({ key: publicKey, dsaEncoding: "ieee-p1363" }, Buffer.from(sig, "base64url"))).toBe(true);

    expect(await push.send({ token: "weg", sandbox: false, payload: {} })).toBe(false);
    await expect(push.send({ token: "kaputt", sandbox: false, payload: {} })).rejects.toThrow(/403 InvalidProviderToken/);
    await expect(push.send({ token: "ok", sandbox: true, payload: {} })).rejects.toThrow();
    expect(() => new ApplePush({ pem: "Unsinn", keyId: "a", teamId: "b", topic: "c" })).toThrow();
  });
});

const url = process.env.TEST_DATABASE_URL;

describe.skipIf(!url)("Neuigkeiten", () => {
  const db = createDb(url ?? "postgres://invalid");
  const tokens: Record<string, string> = {};
  const ids: Record<string, string> = {};
  let app: ReturnType<typeof buildApp>;
  let root: string;
  let news: News;
  let sent: PushMessage[];
  let gone: string[];
  let events: Map<string, CalendarEvent>;
  const cal: CalendarProvider = {
    list: async (from, to) => [...events.values()].filter((e) => new Date(e.start) < to && new Date(e.end) > from),
    get: async (id) => events.get(id) ?? null,
    create: async (i, by) => {
      const e = event(`app${events.size}`, i.title, 0, { start: i.start, end: i.end, createdById: by.id, createdBy: by.name, origin: "online" });
      events.set(e.id, e);
      return e;
    },
    update: async (id, i) => {
      const e = { ...events.get(id)!, ...Object.fromEntries(Object.entries(i).filter(([, v]) => v !== undefined)) } as CalendarEvent;
      events.set(id, e);
      return e;
    },
    remove: async (id) => { events.delete(id); },
  };

  const call = (user: string, method: string, p: string, payload?: unknown) =>
    app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });
  const list = async (user: string) => {
    await news.idle();
    return (await call(user, "GET", "/news")).json() as { total: number; items: NewsItem[] };
  };
  const brief = async (user: string) => (await list(user)).items.map((i) => [i.kind, i.personal, i.title, i.count]);
  const device = (user: string, sandbox = false) =>
    call(user, "POST", "/devices", { token: Buffer.from(user.padEnd(20, "-")).toString("hex"), sandbox });
  /** Mitteilungen eines Benutzers seit dem letzten Aufruf */
  const pushes = async (user: string) => {
    await news.idle();
    const token = Buffer.from(user.padEnd(20, "-")).toString("hex");
    const mine = sent.filter((m) => m.token === token).map((m) => m.payload as { aps: Record<string, unknown> });
    sent = sent.filter((m) => m.token !== token);
    return mine;
  };
  const check = async () => {
    const changes = await checkCalendar(db, cal);
    news.calendar(changes);
    await news.idle();
    return changes.map((c) => [c.type, c.event.id]);
  };

  beforeEach(async () => {
    await news?.idle();
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    sent = [];
    gone = [];
    events = new Map();
    news = new News(db, { send: async (m) => { sent.push(m); return !gone.includes(m.token); } }, (m) => { throw new Error(m); });
    app = buildApp({ db, storage: new Storage(root), calendar: cal, news, config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined } });
    await ensureAdmin(db, "chef", "chef-passwort");
    const login = async (u: string) => {
      const s = (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username: u, password: `${u}-passwort` } })).json();
      tokens[u] = s.token;
      ids[u] = s.user.id;
    };
    await login("chef");
    for (const u of ["max", "eva"]) {
      await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role: "mitarbeiter", password: `${u}-passwort` });
      await login(u);
      await device(u);
    }
    await db.query("UPDATE users SET hiw_kategorie = 1, hiw_kategorie_name = 'MAX' WHERE id = $1", [ids.max]);
  });
  afterAll(async () => {
    await news?.idle();
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  it("zählt Chats: Projekt als Mitglied persönlich, Firmen-Chat und fremde Projekte für alle", async () => {
    const customer = (await call("chef", "POST", "/customers", { name: "Familie B" })).json();
    const p = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Kino", memberIds: [ids.max] })).json();
    expect(await brief("max")).toEqual([["projekt", true, "Du bist jetzt in einem Projekt dabei", 1]]);
    expect(await brief("eva")).toEqual([]);
    expect(await pushes("max")).toMatchObject([{ aps: { badge: 1, sound: "default", alert: { body: "Familie B – Kino" } }, art: "projekt", ref: p.id }]);

    const chat = (await call("max", "GET", `/projects/${p.id}/chat`)).json();
    await call("chef", "POST", `/chats/${chat.id}/messages`, { body: "Moin" });
    await call("chef", "POST", `/chats/${chat.id}/messages`, { body: "Leinwand ist da" });
    const global = (await call("max", "GET", "/chats")).json()[0];
    await call("chef", "POST", `/chats/${global.id}/messages`, { body: "Weihnachtsfeier!" });
    const l = await list("max");
    expect(l.total).toBe(4);
    expect(l.items.map((i) => [i.title, i.personal, i.count])).toEqual([
      ["Firmen-Chat", false, 1], ["Familie B – Kino", true, 2], ["Du bist jetzt in einem Projekt dabei", true, 1],
    ]);
    const got = await pushes("max");
    expect(got.map((g) => g.aps.badge).at(-1)).toBe(4);
    expect(got.at(-1)).toMatchObject({ aps: { "interruption-level": "passive", alert: { title: "Firmen-Chat", body: "chef: Weihnachtsfeier!" } }, art: "chat" });
    expect(got.at(-1)!.aps.sound).toBeUndefined();
    // Eva sieht nur den Firmen-Chat und erfährt nichts vom Projekt
    expect(await pushes("eva")).toMatchObject([{ aps: { badge: 1 } }]);

    // gelesen: Zahl sinkt, ohne eine Mitteilung zu zeigen
    await call("max", "POST", `/chats/${chat.id}/read`);
    expect(await pushes("max")).toEqual([{ aps: { badge: 2 } }]);
    const item = (await list("max")).items.find((i) => i.kind === "projekt")!;
    await call("eva", "POST", "/news/read", { ids: [item.id] });
    expect((await list("max")).total).toBe(2);
    await call("max", "POST", "/news/read", { ids: [item.id] });
    expect((await list("max")).total).toBe(1);
  });

  it("meldet Termine aus HIW: eigene persönlich, erster Lauf still, Unsichtbares gar nicht", async () => {
    events.set("a", event("a", "[MAX] Montage", 5));
    events.set("b", event("b", "[EVA] Aufmaß", 6));
    expect(await check()).toEqual([]);
    expect((await list("max")).total).toBe(0);

    events.set("c", event("c", "[MAX] Service", 8));
    // vom Abgleich ergänzte HIW-Nummer ist keine Änderung
    events.set("a", { ...events.get("a")!, hiwNr: "4711" });
    expect(await check()).toEqual([["neu", "c"]]);
    expect(await brief("max")).toEqual([["termin", true, "Neuer Termin", 1]]);
    expect(await brief("eva")).toEqual([["termin", false, "Neuer Termin", 1]]);

    // verschoben: bleibt eine Neuigkeit, mit neuer Uhrzeit
    events.set("c", { ...events.get("c")!, start: inHours(10), end: inHours(11) });
    expect(await check()).toEqual([["geaendert", "c"]]);
    expect(await brief("max")).toEqual([["termin", true, "Neuer Termin", 1]]);
    // an einen Kollegen abgegeben: betrifft beide
    events.set("a", { ...events.get("a")!, title: "[EVA] Montage" });
    await check();
    expect((await list("max")).items[0]).toMatchObject({ title: "Termin geändert", personal: true });
    // abgesagt; weit nach hinten verschoben ist nicht abgesagt
    events.delete("b");
    events.set("c", { ...events.get("c")!, start: inHours(24 * 90), end: inHours(24 * 90 + 1) });
    expect((await check()).sort()).toEqual([["abgesagt", "b"], ["geaendert", "c"]]);
    expect(await check()).toEqual([]);
  });

  it("hält Termine, die nur in den Zeitraum rutschen, nicht für neu", async () => {
    await check();
    events.set("spaet", event("spaet", "[MAX] Wartung", 24 * 59));
    await db.query("UPDATE calendar_watch SET seen_until = now() + interval '58 days'");
    expect(await check()).toEqual([]);
    expect(await check()).toEqual([]);
  });

  it("fasst viele Termine auf einmal zu einer Mitteilung zusammen", async () => {
    await check();
    for (let i = 0; i < 10; i++) events.set(`x${i}`, event(`x${i}`, i ? "[EVA] Tour" : "[MAX] Tour", 5 + i));
    await check();
    expect(await pushes("max")).toMatchObject([{ aps: { badge: 10, alert: { title: "10 Neuigkeiten", body: "1 davon betrifft dich." } } }]);
  });

  it("meldet Termine aus der App den anderen, aber nicht doppelt", async () => {
    await check();
    const e = (await call("max", "POST", "/calendar/events", { title: "Beratung", start: inHours(3), end: inHours(4) })).json();
    expect(await brief("max")).toEqual([]);
    expect(await brief("eva")).toEqual([["termin", false, "Neuer Termin", 1]]);
    expect(await check()).toEqual([]);
    await pushes("eva");
    await call("max", "PATCH", `/calendar/events/${e.id}`, { title: "Beratung" });
    expect(await pushes("eva")).toEqual([]);
    await call("chef", "DELETE", `/calendar/events/${e.id}`);
    expect(await brief("eva")).toEqual([["termin", false, "Termin abgesagt", 1]]);
    expect(await brief("max")).toEqual([["termin", true, "Termin abgesagt", 1]]);
    expect(await check()).toEqual([]);
    // Nachtrag für gestern ist keine Neuigkeit
    await call("max", "POST", "/calendar/events", { title: "Alt", start: inHours(-20), end: inHours(-19) });
    expect((await list("eva")).total).toBe(1);
  });

  it("zählt offene Anträge bei den Freigebenden und meldet die Entscheidung", async () => {
    await device("chef");
    const e = (await call("max", "POST", "/overtime", { date: "2026-01-05", minutes: 90 })).json();
    expect(await brief("chef")).toEqual([["antraege", true, "Anträge warten auf dich", 1]]);
    expect(await pushes("chef")).toMatchObject([{ aps: { badge: 1, alert: { body: "MAX: 1 Std. 30 Min. am 05.01.2026" } } }]);
    expect(await brief("max")).toEqual([]);
    await call("chef", "POST", `/overtime/${e.id}/decision`, { status: "abgelehnt", reason: "Doppelt", version: e.version });
    expect((await list("max")).items).toMatchObject([{ kind: "ueberstunden", personal: true, title: "Überstunden abgelehnt", body: "1 Std. 30 Min. am 05.01.2026, Grund: Doppelt" }]);
    expect((await list("chef")).total).toBe(0);
    expect(await pushes("chef")).toEqual([{ aps: { badge: 0 } }]);
  });

  it("schickt nur an angemeldete Geräte des richtigen Benutzers", async () => {
    const global = (await call("chef", "GET", "/chats")).json()[0];
    const say = () => call("chef", "POST", `/chats/${global.id}/messages`, { body: "Hallo" });
    const devices = async () => (await db.query("SELECT user_id FROM devices")).rows.map((r) => r.user_id).sort();
    expect((await call("max", "POST", "/devices", { token: "../x", sandbox: true })).statusCode).toBe(400);
    // Apple kennt Evas Gerät nicht mehr
    gone = [Buffer.from("eva".padEnd(20, "-")).toString("hex")];
    await say();
    await news.idle();
    expect(await devices()).toEqual([ids.max]);
    // Abmelden nimmt das Gerät mit
    await call("max", "POST", "/auth/logout");
    expect(await devices()).toEqual([]);
    sent = [];
    await say();
    await news.idle();
    expect(sent).toEqual([]);
  });
});
