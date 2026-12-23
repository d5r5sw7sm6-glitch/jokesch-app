import { generateKeyPairSync, createVerify } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import {
  CalendarError,
  GoogleCalendar,
  titleWithCategory,
  type CalendarEvent,
  type CalendarProvider,
  type EventInput,
} from "../src/calendar.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";

describe("GoogleCalendar (Google-API simuliert)", () => {
  const { privateKey, publicKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const account = {
    client_email: "test@projekt.iam.gserviceaccount.com",
    private_key: privateKey.export({ type: "pkcs8", format: "pem" }).toString(),
  };

  function fakeGoogle(handler: (url: URL, init: RequestInit) => { status?: number; body?: unknown }) {
    const calls: { url: URL; init: RequestInit }[] = [];
    const fn = (async (input: string | URL, init: RequestInit = {}) => {
      const url = new URL(input.toString());
      calls.push({ url, init });
      if (url.hostname === "oauth2.googleapis.com") {
        const assertion = new URLSearchParams(init.body as URLSearchParams).get("assertion")!;
        const [h, c, sig] = assertion.split(".");
        const ok = createVerify("RSA-SHA256").update(`${h}.${c}`).verify(publicKey, Buffer.from(sig, "base64url"));
        const claims = JSON.parse(Buffer.from(c, "base64url").toString());
        if (!ok || claims.iss !== account.client_email) return new Response("{}", { status: 400 });
        return Response.json({ access_token: "tok", expires_in: 3600 });
      }
      expect(new Headers(init.headers).get("authorization")).toBe("Bearer tok");
      const r = handler(url, init);
      return r.status === 204 ? new Response(null, { status: 204 }) : Response.json(r.body ?? {}, { status: r.status ?? 200 });
    }) as typeof fetch;
    return { fn, calls };
  }

  it("liest Termine seitenweise, lässt abgesagte weg und erkennt HIW- und ganztägige Termine", async () => {
    const g = fakeGoogle((url) => {
      expect(url.pathname).toBe("/calendar/v3/calendars/firma%40group.calendar.google.com/events");
      expect(url.searchParams.get("singleEvents")).toBe("true");
      if (!url.searchParams.get("pageToken")) {
        return {
          body: {
            items: [
              {
                id: "a1",
                summary: "[Montage] TV-Lift",
                start: { dateTime: "2026-12-22T09:00:00+01:00" },
                end: { dateTime: "2026-12-22T11:00:00+01:00" },
                location: "Musterstraße 1",
                extendedProperties: { private: { hiw_nr: "4711" } },
                creator: { email: account.client_email },
              },
              {
                id: "c3", summary: "Im Google-Kalender angelegt",
                start: { dateTime: "2026-12-22T10:00:00+01:00" }, end: { dateTime: "2026-12-22T11:00:00+01:00" },
                extendedProperties: { private: { hiw_nr: "4712" } },
                creator: { email: "person@example.com" },
              },
              { id: "x", status: "cancelled" },
            ],
            nextPageToken: "seite2",
          },
        };
      }
      return { body: { items: [{ id: "b2", summary: "Betriebsurlaub", start: { date: "2026-12-24" }, end: { date: "2026-12-27" } }] } };
    });
    const cal = new GoogleCalendar(account, "firma@group.calendar.google.com", g.fn);
    const events = await cal.list(new Date("2026-12-21"), new Date("2027-01-31"));
    expect(events.map((e) => e.id)).toEqual(["a1", "c3", "b2"]);
    expect(events[0]).toMatchObject({ title: "[Montage] TV-Lift", hiwNr: "4711", allDay: false, location: "Musterstraße 1", origin: "hiw" });
    // vom Sync nach HIW übernommen, aber online angelegt
    expect(events[1]).toMatchObject({ hiwNr: "4712", origin: "online" });
    expect(events[2]).toMatchObject({ allDay: true, start: "2026-12-24", end: "2026-12-27", hiwNr: null, origin: "online" });
    // Token wird wiederverwendet: 1x Anmeldung, 2x Termine
    expect(g.calls.filter((c) => c.url.hostname === "oauth2.googleapis.com")).toHaveLength(1);
  });

  it("legt Termine mit App-Ersteller an, ändert per PATCH und meldet Fehler verständlich", async () => {
    let sent: Record<string, unknown> = {};
    const g = fakeGoogle((url, init) => {
      if (init.method === "POST") {
        sent = JSON.parse(init.body as string);
        return { body: { id: "neu", ...sent } };
      }
      if (init.method === "PATCH") {
        sent = JSON.parse(init.body as string);
        return { body: { id: "neu", summary: sent.summary, start: { dateTime: "2026-12-22T08:00:00Z" }, end: { dateTime: "2026-12-22T09:00:00Z" } } };
      }
      if (url.pathname.endsWith("/weg")) return { status: 404 };
      if (init.method === "DELETE") return { status: 204 };
      return { status: 403 };
    });
    const cal = new GoogleCalendar(account, "firma", g.fn);
    const e = await cal.create(
      { title: "Aufmaß", start: "2026-12-22T08:00:00Z", end: "2026-12-22T09:00:00Z", location: "Lager" },
      { id: "u1", name: "Max" },
    );
    expect(sent).toMatchObject({
      summary: "Aufmaß",
      location: "Lager",
      start: { dateTime: "2026-12-22T08:00:00.000Z", timeZone: "Europe/Berlin" },
      extendedProperties: { private: { app_user_id: "u1", app_user_name: "Max" } },
    });
    expect(e).toMatchObject({ id: "neu", createdBy: "Max", createdById: "u1" });

    await cal.update("neu", { title: "Aufmaß Küche" });
    expect(sent).toEqual({ summary: "Aufmaß Küche" });

    await cal.create({ title: "Urlaub", start: "2026-12-24", end: "2026-12-25", allDay: true }, { id: "u1", name: "Max" });
    expect(sent).toMatchObject({ start: { date: "2026-12-24" }, end: { date: "2026-12-25" } });

    // Farbe in HIW: „[Name]“ vor den Titel, ähnlichste Google-Farbe, Nummer für den Abgleich
    await cal.create(
      { title: "[Alt] Aufmaß", start: "2026-12-22T08:00:00Z", end: "2026-12-22T09:00:00Z", hiwKategorie: { nr: 10001, name: "Montage", color: "#0080FF" } },
      { id: "u1", name: "Max" },
    );
    expect(sent).toMatchObject({
      summary: "[Montage] Aufmaß",
      colorId: "7",
      extendedProperties: { private: { app_user_id: "u1", hiw_kategorie: "10001" } },
    });
    await cal.update("neu", { title: "Aufmaß", hiwKategorie: null });
    expect(sent).toEqual({ summary: "Aufmaß", colorId: null, extendedProperties: { private: { hiw_kategorie: "" } } });

    await expect(cal.remove("neu")).resolves.toBeUndefined();
    await expect(cal.remove("weg")).rejects.toMatchObject({ status: 404 });
    await expect(cal.list(new Date(), new Date())).rejects.toThrow(/freigegeben/);
    expect(await cal.get("weg")).toBeNull();
  });
});

/** Kalender im Speicher für die API-Tests */
class MemoryCalendar implements CalendarProvider {
  events = new Map<string, CalendarEvent>();
  private n = 0;
  async list(from: Date, to: Date) {
    return [...this.events.values()].filter((e) => new Date(e.start) < to && new Date(e.end) > from);
  }
  async get(id: string) {
    return this.events.get(id) ?? null;
  }
  async create(i: EventInput, by: { id: string; name: string }) {
    const e: CalendarEvent = {
      id: `ev${++this.n}`, title: i.hiwKategorie === undefined ? i.title : titleWithCategory(i.title, i.hiwKategorie),
      start: i.start, end: i.end, allDay: !!i.allDay,
      location: i.location ?? null, description: i.description ?? null,
      createdBy: by.name, createdById: by.id, hiwNr: null, hiwKategorie: i.hiwKategorie?.nr ?? null,
      colorId: null, origin: "online", htmlLink: null,
    };
    this.events.set(e.id, e);
    return e;
  }
  async update(id: string, i: Partial<EventInput>) {
    const e = this.events.get(id);
    if (!e) throw new CalendarError(404, "Termin nicht gefunden");
    const { hiwKategorie, ...rest } = i;
    Object.assign(e, Object.fromEntries(Object.entries(rest).filter(([, v]) => v !== undefined)));
    if (hiwKategorie !== undefined) {
      e.hiwKategorie = hiwKategorie?.nr ?? null;
      if (i.title !== undefined) e.title = titleWithCategory(i.title, hiwKategorie);
    }
    return e;
  }
  async remove(id: string) {
    this.events.delete(id);
  }
}

const url = process.env.TEST_DATABASE_URL;

describe.skipIf(!url)("Kalender-API", () => {
  const db = createDb(url ?? "postgres://invalid");
  let root: string;
  let cal: MemoryCalendar;
  let app: ReturnType<typeof buildApp>;
  const tokens: Record<string, string> = {};
  const call = (user: string, method: string, p: string, payload?: unknown) =>
    app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });

  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    root = await mkdtemp(path.join(tmpdir(), "jokesch-kal-"));
    cal = new MemoryCalendar();
    app = buildApp({
      db, storage: new Storage(root), calendar: cal,
      config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined },
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    const login = async (u: string, p: string) =>
      (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username: u, password: p } })).json().token;
    tokens.chef = await login("chef", "chef-passwort");
    for (const u of ["max", "eva"]) {
      await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role: "mitarbeiter", password: `${u}-passwort` });
      tokens[u] = await login(u, `${u}-passwort`);
    }
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  it("Werkstattleiter ändern alle Termine, solange das Recht an ist", async () => {
    const start = new Date(Date.now() + 3600_000).toISOString();
    const end = new Date(Date.now() + 7200_000).toISOString();
    const e = (await call("eva", "POST", "/calendar/events", { title: "Montage", start, end })).json();
    const max = (await call("max", "GET", "/me")).json().id;
    const rename = async () => (await call("max", "PATCH", `/calendar/events/${e.id}`, { title: "Aufmaß" })).statusCode;
    expect(await rename()).toBe(403);
    await call("chef", "PATCH", `/users/${max}`, { role: "werkstattleiter" });
    expect(await rename()).toBe(200);
    await call("chef", "PATCH", `/users/${max}`, { canEditCalendar: false });
    expect(await rename()).toBe(403);
  });

  it("zeigt Termine, Mitarbeiter ändern nur eigene, HIW-Termine nur Chef", async () => {
    const start = new Date(Date.now() + 3600_000).toISOString();
    const end = new Date(Date.now() + 7200_000).toISOString();
    expect((await app.inject({ method: "GET", url: "/api/calendar/events" })).statusCode).toBe(401);

    const res = await call("max", "POST", "/calendar/events", { title: "Montage", start, end, location: "Kunde" });
    expect(res.statusCode).toBe(201);
    const id = res.json().id;
    expect(res.json()).toMatchObject({ createdBy: "MAX", editable: true });

    expect((await call("max", "POST", "/calendar/events", { title: "", start, end })).statusCode).toBe(400);
    expect((await call("max", "POST", "/calendar/events", { title: "X", start: end, end: start })).statusCode).toBe(400);

    const hiw = await cal.create({ title: "[Service] Wartung", start, end }, { id: "", name: "" });
    Object.assign(hiw, { createdBy: null, createdById: null, hiwNr: "4711" });

    const list = (await call("eva", "GET", "/calendar/events")).json();
    expect(list.map((e: { id: string; editable: boolean }) => [e.id, e.editable])).toEqual([[id, false], [hiw.id, false]]);

    expect((await call("eva", "PATCH", `/calendar/events/${id}`, { title: "Nö" })).statusCode).toBe(403);
    expect((await call("max", "PATCH", `/calendar/events/${id}`, { title: "Montage Küche" })).json().title).toBe("Montage Küche");
    expect((await call("max", "PATCH", `/calendar/events/${id}`, { start })).statusCode).toBe(400);
    expect((await call("max", "DELETE", `/calendar/events/${hiw.id}`)).statusCode).toBe(403);
    expect((await call("chef", "PATCH", `/calendar/events/${hiw.id}`, { location: "Werkstatt" })).statusCode).toBe(200);
    expect((await call("eva", "DELETE", `/calendar/events/${id}`)).statusCode).toBe(403);
    expect((await call("max", "DELETE", `/calendar/events/${id}`)).statusCode).toBe(200);
    expect((await call("max", "DELETE", `/calendar/events/${id}`)).statusCode).toBe(404);
    expect((await call("max", "DELETE", `/calendar/events/..%2Fx`)).statusCode).toBe(400);
  });

  it("sucht Termine nach Kunde, Stichwort und Titel, auch vergangene", async () => {
    const DAY = 86_400_000;
    const at = (days: number) => ({
      start: new Date(Date.now() + days * DAY).toISOString(),
      end: new Date(Date.now() + days * DAY + 3600_000).toISOString(),
    });
    const by = { id: "", name: "" };
    await cal.create({ title: "[Montage] TV-Lift", description: "HIW-Kunde 4711: Familie Müßig, Beispielweg 1", ...at(20) }, by);
    await cal.create({ title: "Aufmaß Küche", location: "Familie Müßig", ...at(3) }, by);
    await cal.create({ title: "Wartung", description: "Familie Müßig", ...at(-300) }, by);
    await cal.create({ title: "Wartung", description: "Familie Müßig", ...at(-100) }, by);
    await cal.create({ title: "Familie Müßig, viel zu alt", ...at(-900) }, by);
    const search = async (q: string) => (await call("eva", "GET", `/calendar/search?q=${encodeURIComponent(q)}`)).json() as { title: string; start: string; editable: boolean }[];

    // kommende zuerst (nächster zuerst), dann vergangene (neuester zuerst); Umlaute und Groß/Klein egal
    const hits = await search("mussig");
    expect(hits.map((e) => e.title)).toEqual(["Aufmaß Küche", "[Montage] TV-Lift", "Wartung", "Wartung"]);
    expect(Date.parse(hits[2]!.start)).toBeGreaterThan(Date.parse(hits[3]!.start));
    expect(hits[0]!.editable).toBe(false);
    // alle Wörter müssen vorkommen, auch Wortteile und Kundennummer
    expect((await search("tv-li MÜSSIG")).map((e) => e.title)).toEqual(["[Montage] TV-Lift"]);
    expect(await search("4711")).toHaveLength(1);
    expect(await search("gibtesnicht")).toEqual([]);
    // eben angelegter Termin ist sofort zu finden
    expect((await call("eva", "POST", "/calendar/events", { title: "Neu bei Müßig", ...at(1) })).statusCode).toBe(201);
    expect((await search("Müßig"))[0]).toMatchObject({ title: "Neu bei Müßig", editable: true });
    expect((await call("eva", "GET", "/calendar/search?q=x")).statusCode).toBe(400);
  });

  it("gibt neuen Terminen automatisch die HIW-Farbe des Benutzers", async () => {
    const hiw = {
      search: async () => [],
      categories: async () => [
        { nr: 10001, name: "Montage", color: "#0080FF" },
        { nr: 10002, name: "Werkstatt", color: "#FF00FF" },
      ],
    };
    app = buildApp({
      db, storage: new Storage(root), calendar: cal, hiw,
      config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined },
    });
    const start = new Date(Date.now() + 3600_000).toISOString();
    const end = new Date(Date.now() + 7200_000).toISOString();
    expect((await call("max", "GET", "/hiw/categories")).json()).toHaveLength(2);

    const users = (await call("chef", "GET", "/users")).json() as { id: string; username: string }[];
    const max = users.find((u) => u.username === "max")!;
    // nur Admins, nur Farben, die es in HIW gibt
    expect((await call("max", "PATCH", `/users/${max.id}`, { hiwKategorie: 10001 })).statusCode).toBe(403);
    expect((await call("chef", "PATCH", `/users/${max.id}`, { hiwKategorie: 999 })).statusCode).toBe(400);
    const set = await call("chef", "PATCH", `/users/${max.id}`, { hiwKategorie: 10001 });
    expect(set.json()).toMatchObject({ hiwKategorie: 10001, hiwKategorieName: "Montage", hiwKategorieFarbe: "#0080FF" });
    expect((await call("max", "GET", "/me")).json()).toMatchObject({ hiwKategorie: 10001 });

    // ohne Angabe: eigene Farbe; mit Angabe: die eines Kollegen; null: keine
    const own = (await call("max", "POST", "/calendar/events", { title: "Aufmaß", start, end })).json();
    expect(own).toMatchObject({ title: "[Montage] Aufmaß", hiwKategorie: 10001 });
    const other = (await call("max", "POST", "/calendar/events", { title: "Abholung", start, end, hiwKategorie: 10002 })).json();
    expect(other).toMatchObject({ title: "[Werkstatt] Abholung", hiwKategorie: 10002 });
    const none = (await call("max", "POST", "/calendar/events", { title: "Intern", start, end, hiwKategorie: null })).json();
    expect(none).toMatchObject({ title: "Intern", hiwKategorie: null });
    expect((await call("max", "POST", "/calendar/events", { title: "X", start, end, hiwKategorie: 5 })).statusCode).toBe(400);
    // eva hat keine Farbe: Titel bleibt
    expect((await call("eva", "POST", "/calendar/events", { title: "Termin", start, end })).json()).toMatchObject({ title: "Termin", hiwKategorie: null });

    // Anzeigefarbe: aus der Nummer, aus „[Name]“ (Termine aus HIW), sonst Google-Farbe, sonst keine
    expect(own.color).toBe("#0080FF");
    const fromGoogle = await cal.create({ title: "[Werkstatt] Abholung", start, end }, { id: "", name: "" });
    const plain = await cal.create({ title: "Nur Google", start, end }, { id: "", name: "" });
    plain.colorId = "11";
    const painted = (await call("eva", "GET", "/calendar/events")).json() as { id: string; color: string | null }[];
    const colorOf = (id: string) => painted.find((e) => e.id === id)?.color;
    expect([colorOf(fromGoogle.id), colorOf(plain.id), colorOf(none.id)]).toEqual(["#FF00FF", "#D50000", null]);
    cal.events.delete(fromGoogle.id);
    cal.events.delete(plain.id);

    // ändern: neue Farbe tauscht das Präfix, auch ohne neuen Titel
    const moved = await call("max", "PATCH", `/calendar/events/${own.id}`, { hiwKategorie: 10002 });
    expect(moved.json()).toMatchObject({ title: "[Werkstatt] Aufmaß", hiwKategorie: 10002 });
    const renamed = await call("max", "PATCH", `/calendar/events/${own.id}`, { title: "Aufmaß Küche", hiwKategorie: 10002 });
    expect(renamed.json().title).toBe("[Werkstatt] Aufmaß Küche");

    // Termine aus HIW: Farbe nur in HIW ändern
    const fromHiw = await cal.create({ title: "[Service] Wartung", start, end }, { id: "", name: "" });
    Object.assign(fromHiw, { createdBy: null, createdById: null, hiwNr: "4711", origin: "hiw" });
    expect((await call("chef", "PATCH", `/calendar/events/${fromHiw.id}`, { hiwKategorie: 10001 })).statusCode).toBe(400);

    // Farbe wieder entfernen
    expect((await call("chef", "PATCH", `/users/${max.id}`, { hiwKategorie: null })).json()).toMatchObject({ hiwKategorie: null, hiwKategorieName: null });
  });

  it("meldet 503, wenn der Kalender nicht eingerichtet ist", async () => {
    const off = buildApp({ db, storage: new Storage(root), config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined } });
    const r = await off.inject({ method: "GET", url: "/api/calendar/events", headers: { authorization: `Bearer ${tokens.max}` } });
    expect(r.statusCode).toBe(503);
    expect(r.json().error).toMatch(/nicht eingerichtet/);
    // Andere Routen laufen normal weiter
    expect((await off.inject({ method: "GET", url: "/api/me", headers: { authorization: `Bearer ${tokens.max}` } })).statusCode).toBe(200);
  });
});
