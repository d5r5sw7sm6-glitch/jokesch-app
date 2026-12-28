import { randomUUID } from "node:crypto";
import { mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { CalendarError, googleEventId, type CalendarEvent, type CalendarProvider } from "../src/calendar.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";

const url = process.env.TEST_DATABASE_URL;

/** Die Antwort ging verloren, die App schickt dasselbe mit derselben Kennung noch einmal */
describe.skipIf(!url)("Wiederholtes Senden", () => {
  const db = createDb(url ?? "postgres://invalid");
  const events = new Map<string, CalendarEvent>();
  const calendar: CalendarProvider = {
    list: async () => [...events.values()],
    get: async (id) => events.get(id) ?? null,
    create: async (input, by, id = `google${events.size}`) => {
      if (events.has(id)) throw new CalendarError(409, "Diesen Termin gibt es schon.");
      const e: CalendarEvent = {
        id, title: input.title, start: input.start, end: input.end, allDay: false, location: null, description: null, createdBy: by.name,
        createdById: by.id, hiwNr: null, hiwKategorie: null, colorId: null, origin: "online", htmlLink: null,
      };
      events.set(id, e);
      return e;
    },
    update: async (id) => events.get(id)!,
    remove: async (id) => void events.delete(id),
  };
  let app: ReturnType<typeof buildApp>;
  let root = "";
  const tokens: Record<string, string> = {};
  const post = (who: string, path: string, payload: object, method: "POST" | "PUT" = "POST") =>
    app.inject({ method, url: `/api${path}`, headers: { authorization: `Bearer ${tokens[who]}` }, payload });
  const get = async (path: string, who = "chef") =>
    (await app.inject({ method: "GET", url: `/api${path}`, headers: { authorization: `Bearer ${tokens[who]}` } })).json();
  const login = async (username: string, password: string) => {
    tokens[username] = (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password } })).json().token;
  };
  /** Zweimal dasselbe schicken: beide Antworten nennen denselben Eintrag */
  async function twice(path: string, payload: object, id = randomUUID()) {
    const first = await post("chef", path, { ...payload, id: id.toUpperCase() });
    const second = await post("chef", path, { ...payload, id });
    expect([first.statusCode, second.statusCode], first.body + second.body).toEqual([201, 201]);
    expect(second.json().id).toBe(first.json().id);
    return id;
  }

  beforeAll(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    app = buildApp({
      db, storage: new Storage(root), config: { PROJECT_FOLDERS: ["Fotos"], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example" }, calendar,
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    await login("chef", "chef-passwort");
    await post("chef", "/users", { username: "max", displayName: "Max", role: "mitarbeiter", password: "max-passwort" });
    await login("max", "max-passwort");
  });
  afterAll(async () => {
    await db.end();
    await rm(root, { recursive: true, force: true });
  });

  it("legt Überstunden und Buchungen nur einmal an", async () => {
    const entry = { kind: "ueberstunden", date: "2026-12-21", minutes: 120, note: "Montage" };
    const id = await twice("/overtime", entry);
    expect(await get("/overtime")).toMatchObject({ entries: [{ id }], account: { openOvertime: 120 } });

    // inzwischen im Formular geändert: nicht still den alten Stand behalten
    expect((await post("chef", "/overtime", { ...entry, minutes: 180, id })).statusCode).toBe(409);
    // fremde Kennung
    expect((await post("max", "/overtime", { ...entry, id })).statusCode).toBe(409);
    expect((await get("/overtime", "max")).entries).toEqual([]);

    // zwei verschiedene Einträge mit gleichem Inhalt bleiben möglich, auch ohne Kennung (ältere App)
    await post("chef", "/overtime", entry);
    await post("chef", "/overtime", { ...entry, id: randomUUID() });
    expect((await get("/overtime")).entries).toHaveLength(3);

    const me = (await get("/me")).id;
    expect((await post("chef", `/overtime/accounts/${me}/start`, { minutes: 100 }, "PUT")).statusCode).toBe(200);
    // Das Konto reicht nur für eine Buchung: Die Wiederholung darf nicht daran scheitern
    await twice("/overtime/bookings", { userId: me, date: "2026-12-22", minutes: 90, note: null });
    expect((await get("/overtime")).account.balance).toBe(10);
  });

  it("schickt Nachrichten nur einmal, auch mit neu hochgeladenem Anhang", async () => {
    const chat = (await get("/chats"))[0].id;
    const upload = async () => (await app.inject({
      method: "POST", url: `/api/chats/${chat}/attachments?name=a.txt`, payload: Buffer.from("x"),
      headers: { authorization: `Bearer ${tokens.chef}`, "content-type": "application/octet-stream" },
    })).json().id as string;
    const id = randomUUID();
    const first = await post("chef", `/chats/${chat}/messages`, { id, body: "Hallo", attachmentIds: [await upload()] });
    const second = await post("chef", `/chats/${chat}/messages`, { id, body: "Hallo", attachmentIds: [await upload()] });
    expect([first.statusCode, second.statusCode]).toEqual([201, 201]);
    expect(second.json()).toEqual(first.json());
    expect(await get(`/chats/${chat}/messages`)).toHaveLength(1);
    expect((await post("max", `/chats/${chat}/messages`, { id, body: "Hallo" })).statusCode).toBe(409);
  });

  it("legt Termine nur einmal an", async () => {
    const event = { title: "Aufmaß", start: "2027-01-05T08:00:00Z", end: "2027-01-05T09:00:00Z", hiwKategorie: null };
    const id = randomUUID();
    const [first, second] = [await post("chef", "/calendar/events", { ...event, id }), await post("chef", "/calendar/events", { ...event, id })];
    expect([first.statusCode, second.statusCode]).toEqual([201, 201]);
    expect(second.json()).toEqual(first.json());
    expect([...events.keys()]).toEqual([googleEventId(id)]);
    expect((await post("max", "/calendar/events", { ...event, id })).statusCode).toBe(409);
    events.clear();
    expect(googleEventId("00000000-0000-4000-8000-000000000000")).toMatch(/^[0-9a-v]{26}$/);
    expect(googleEventId("ffffffff-ffff-4fff-bfff-ffffffffffff")).toMatch(/^[0-9a-v]{26}$/);
  });

  it("legt Kunden, Projekte und ihre Ordner nur einmal an", async () => {
    const customerId = await twice("/customers", { name: "Familie Beispiel", phone: "0211 1" });
    expect(await get("/customers")).toHaveLength(1);
    const id = await twice("/projects", { customerId, name: "Heimkino", allMembers: true });
    expect(await get("/projects")).toMatchObject([{ id }]);
    expect(await readdir(path.join(root, "Familie Beispiel"))).toEqual(["Heimkino"]);
  });

  it("bucht Urlaub, Korrekturen und Betriebsferien nur einmal", async () => {
    const me = (await get("/me")).id;
    const year = new Date().getFullYear() + 1;
    const account = {
      year, claim: 28, carry: 0, days: [1, 2, 3, 4, 5], daysFrom: "2020-01-01", correction: 2, reason: "Nachtrag", id: randomUUID(),
    };
    for (const _ of [1, 2]) expect((await post("chef", `/leave/accounts/${me}`, account, "PUT")).statusCode).toBe(200);
    expect((await get(`/leave/accounts/${me}?year=${year}`)).account).toMatchObject({ corrections: 2, rest: 30 });
    expect((await post("chef", `/leave/accounts/${me}`, { ...account, correction: 3 }, "PUT")).statusCode).toBe(409);

    await twice("/leave", { kind: "urlaub", from: `${year}-06-07`, to: `${year}-06-11` });
    expect((await get(`/leave?year=${year}`)).requests).toHaveLength(1);

    const block = { kind: "sperre", name: "Messe", from: `${year}-09-01`, to: `${year}-09-05`, id: randomUUID() };
    for (const _ of [1, 2]) expect((await post("chef", "/leave/blocks", block)).statusCode).toBe(201);
    expect((await get("/leave/rules")).blocks).toHaveLength(1);
  });
});
