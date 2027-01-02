import { randomUUID } from "node:crypto";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { CalendarError, type CalendarEvent, type CalendarProvider } from "../src/calendar.js";
import { checkCalendar } from "../src/calendar-watch.js";
import { createDb } from "../src/db.js";
import { addDays } from "../src/leave-days.js";
import { migrate } from "../src/migrate.js";
import { berlinDay } from "../src/overtime.js";
import { PrivateCalendars } from "../src/private-calendar.js";
import { Storage } from "../src/storage.js";

const url = process.env.TEST_DATABASE_URL;

describe.skipIf(!url)("Privater Kalender", () => {
  const db = createDb(url ?? "postgres://invalid");
  let app: ReturnType<typeof buildApp>;
  let root: string;
  let calendars: PrivateCalendars;
  let events: Map<string, CalendarEvent>;
  let offline: boolean;
  let created: number;
  let tokens: Record<string, string>;
  const cal: CalendarProvider = {
    list: async (from, to) => [...events.values()].filter((e) => new Date(e.start) < to && new Date(e.end) > from),
    get: async (id) => events.get(id) ?? null,
    create: async (i, by) => {
      if (offline) throw new Error("Google aus");
      const e: CalendarEvent = {
        id: `app${++created}`, title: i.hiwKategorie ? `[${i.hiwKategorie.name}] ${i.title}` : i.title, start: i.start, end: i.end, allDay: !!i.allDay,
        location: i.location ?? null, description: i.description ?? null, createdBy: by.name, createdById: by.id, hiwNr: null,
        hiwKategorie: i.hiwKategorie?.nr ?? null, colorId: null, origin: "online", htmlLink: null,
      };
      events.set(e.id, e);
      return e;
    },
    update: async (id, i) => {
      const e = { ...events.get(id)!, ...i } as unknown as CalendarEvent;
      events.set(id, e);
      return e;
    },
    remove: async (id) => { if (!events.delete(id)) throw new CalendarError(404, "Termin nicht gefunden"); },
  };

  const phone = randomUUID();
  const HOUR = 3_600_000;
  const block = (hours: number, length = 1) => {
    const start = Math.ceil(Date.now() / HOUR) * HOUR + hours * HOUR;
    return { start: new Date(start).toISOString(), end: new Date(start + length * HOUR).toISOString(), allDay: false };
  };
  const call = (user: string, method: string, p: string, payload?: unknown) =>
    app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });
  const put = async (blocks: unknown[], more: object = {}) => {
    const r = await call("boss", "PUT", "/calendar/private", { device: phone, deviceName: "iPhone", takeOver: true, blocks, ...more });
    await calendars.idle();
    return r;
  };
  const times = () => [...events.values()].map((e) => e.start).sort();

  beforeEach(async () => {
    await calendars?.idle();
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    events = new Map();
    offline = false;
    created = 0;
    tokens = {};
    calendars = new PrivateCalendars(db, cal, () => {});
    app = buildApp({ db, storage: new Storage(root), calendar: cal, privateCalendars: calendars, config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined } });
    await ensureAdmin(db, "boss", "geheim-genug");
    await db.query("UPDATE users SET hiw_kategorie = 10006, hiw_kategorie_name = 'Boss', hiw_kategorie_farbe = '#0080FF'");
    const login = async (username: string, password: string) =>
      (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password } })).json().token as string;
    tokens.boss = await login("boss", "geheim-genug");
    const lena = await call("boss", "POST", "/users", { username: "lena", displayName: "Lena", password: "auch-geheim-1", role: "mitarbeiter" });
    expect(lena.statusCode).toBeLessThan(300);
    tokens.lena = await login("lena", "auch-geheim-1");
  });

  afterAll(async () => {
    await calendars?.idle();
    if (root) await rm(root, { recursive: true, force: true });
    await db.end();
  });

  it("trägt nur Zeiten ein, folgt Änderungen und meldet sie niemandem", async () => {
    await checkCalendar(db, cal);
    const day = addDays(berlinDay(new Date()), 5);
    const allDay = { start: day, end: addDays(day, 2), allDay: true };
    const r = await put([block(2), block(2), block(5), allDay]);
    expect(r.json()).toMatchObject({ device: phone, deviceName: "iPhone", count: 3 });
    expect([...events.values()].map((e) => e.title)).toEqual(Array(3).fill("[Boss] Termin privat"));
    expect([...events.values()].every((e) => e.location === null && e.description === null)).toBe(true);
    expect([...events.values()].find((e) => e.allDay)).toMatchObject({ start: allDay.start, end: allDay.end });

    // unverändert: dieselben Termine; verschoben und gelöscht: zieht nach
    const same = [...events.values()].find((e) => e.start === block(2).start)!.id;
    await put([block(2), block(7)], { takeOver: false });
    expect(times()).toEqual([block(2).start, block(7).start]);
    expect(events.has(same)).toBe(true);
    expect(await checkCalendar(db, cal)).toEqual([]);
  });

  it("nimmt nichts als Zeiten an und nur von Admins", async () => {
    expect((await put([{ ...block(2), title: "Zahnarzt" }])).statusCode).toBe(400);
    expect((await put([block(2, -1)])).statusCode).toBe(400);
    expect(events.size).toBe(0);
    for (const method of ["GET", "PUT", "DELETE"]) expect((await call("lena", method, "/calendar/private")).statusCode).toBe(403);
  });

  it("lässt sich im Firmenkalender nicht ändern und wird dort wiederhergestellt", async () => {
    await put([block(2), block(5)]);
    const [a, b] = [...events.keys()];
    const list = (await call("boss", "GET", "/calendar/events")).json();
    expect(list.map((e: { editable: boolean }) => e.editable)).toEqual([false, false]);
    expect((await call("boss", "DELETE", `/calendar/events/${a}`)).statusCode).toBe(409);
    expect((await call("boss", "PATCH", `/calendar/events/${a}`, { title: "x" })).json().error).toContain("privaten Kalender");
    // in HIW oder Google geändert
    events.delete(a);
    events.set(b, { ...events.get(b)!, start: block(8).start, end: block(8).end });
    await calendars.checkAll();
    expect(times()).toEqual([block(2).start, block(5).start]);
  });

  it("lässt Vergangenes stehen und entfernt beim Ausschalten alles", async () => {
    await put([block(2), block(5)]);
    await db.query("UPDATE private_blocks SET ends_at = now() - interval '1 minute' WHERE starts = $1", [block(2).start]);
    await put([]);
    expect(times()).toEqual([block(2).start]);
    expect((await call("boss", "DELETE", "/calendar/private")).json()).toEqual({ device: null, deviceName: null, syncedAt: null, count: 0 });
    await calendars.idle();
    expect(events.size).toBe(0);
    expect((await db.query("SELECT 1 FROM private_blocks")).rowCount).toBe(0);
    // Übertragung, die das Ausschalten überholt hat
    expect((await put([block(2)], { takeOver: false })).statusCode).toBe(409);
  });

  it("überträgt nur von einem Gerät", async () => {
    await put([block(2)]);
    const pad = { device: randomUUID(), deviceName: "iPad" };
    expect((await put([], { ...pad, takeOver: false })).statusCode).toBe(409);
    expect(times()).toEqual([block(2).start]);
    expect((await put([block(5)], pad)).statusCode).toBe(200);
    expect((await put([block(2)], { takeOver: false })).statusCode).toBe(409);
    expect(times()).toEqual([block(5).start]);
  });

  it("holt nach, was Google verpasst hat, und räumt bei gesperrten Konten auf", async () => {
    offline = true;
    expect((await put([block(2)])).json().count).toBe(1);
    expect(events.size).toBe(0);
    offline = false;
    await calendars.checkAll();
    expect(times()).toEqual([block(2).start]);
    await db.query("UPDATE users SET active = false WHERE username = 'boss'");
    await calendars.checkAll();
    expect(events.size).toBe(0);
  });
});
