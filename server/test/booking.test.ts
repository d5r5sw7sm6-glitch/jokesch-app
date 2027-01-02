import { mkdtemp, readdir } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { afterAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { asEvening, berlinTime, type Booking, Bookings, eventNote, freeSlots, MAX_PER_DAY, type Offer, type Settings, type Slot, type SlotInput, type Staff } from "../src/booking.js";
import { cancelledMail, confirmationMail, declinedMail, reminderMail, requestedMail, reviewMail } from "../src/booking-mail.js";
import { sendBookingMails } from "../src/booking-reminders.js";
import { CalendarError, type CalendarEvent, type CalendarProvider } from "../src/calendar.js";
import { createDb } from "../src/db.js";
import type { Mail } from "../src/mail.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";
import { dailyLimit } from "../src/throttle.js";

const event = (id: string, title: string, start: string, end: string, more: Partial<CalendarEvent> = {}): CalendarEvent => ({
  id, title, start, end, allDay: false, location: null, description: null, createdBy: null, createdById: null, hiwNr: null,
  hiwKategorie: null, colorId: null, origin: "hiw", htmlLink: null, ...more,
});

describe("Freie Zeiten", () => {
  const person = (id: string, name: string, nr: number, hours: Staff["hours"]): Staff => ({
    userId: id, displayName: name, publicName: name, email: null, active: true, hours, places: ["showroom", "vorort"], hiwKategorie: nr, hiwKategorieName: name, hiwKategorieFarbe: null,
  });
  const morning = { 1: { vormittag: ["09:00", "12:00"] } } as Staff["hours"];
  const anna = person("a", "Anna", 1, morning), bert = person("b", "Bert", 2, morning);
  const offer: Offer = { id: "o", position: 1, group: "", title: "Beratung", description: "", minutes: 60, bufferMinutes: 0, places: ["showroom"],
    parts: ["vormittag", "nachmittag", "abend"], active: true, questions: [], staff: ["a", "b"] };
  const settings: Settings = { enabled: true, horizonDays: 7, leadHours: 14, cancelHours: 1, stepMinutes: 60, blockUnassigned: true, eveningFrom: "18:00", eveningTo: "20:00", eveningDays: [1], mailTo: null,
    filePlaces: [], reminderPlaces: [], notes: {}, reviewUrl: null, reviewPlaces: [] };
  // Sonntag, 10. Januar 2027, 12 Uhr; der einzige Montag im Zeitraum ist der 11.
  const now = new Date("2027-01-10T11:00:00Z");
  const free = (more: Partial<SlotInput> = {}) => freeSlots({ offer, staff: [anna, bert], settings, events: [], absences: [], closed: [], buffers: new Map(), now, ...more });
  const text = (slots: Slot[]) => slots.map((s) => `${s.start.toISOString().slice(11, 16)} ${s.staff.map((x) => x.displayName).join("+")}`);

  it("bietet eine Zeit an, solange einer von beiden frei ist", () => {
    expect(text(free())).toEqual(["08:00 Anna+Bert", "09:00 Anna+Bert", "10:00 Anna+Bert"]);
    const events = [
      event("1", "[Anna] Montage", "2027-01-11T09:00:00+01:00", "2027-01-11T10:30:00+01:00"),
      event("2", "Planung", "2027-01-11T10:00:00+01:00", "2027-01-11T11:00:00+01:00", { hiwKategorie: 2 }),
    ];
    // 9 Uhr nur Bert, 10 Uhr keiner, 11 Uhr beide
    expect(text(free({ events }))).toEqual(["08:00 Bert", "10:00 Anna+Bert"]);
  });

  it("nimmt zuerst, wer an dem Tag weniger vorhat", () => {
    expect(text(free({ events: [event("1", "[Anna] Montage", "2027-01-11T14:00:00Z", "2027-01-11T15:00:00Z")] }))[0]).toBe("08:00 Bert+Anna");
  });

  it("sperrt bei ganztägigen Terminen, Terminen ohne Mitarbeiter, Feiertagen und Betriebsferien", () => {
    const holiday = event("1", "[Anna] Urlaub", "2027-01-11", "2027-01-12", { allDay: true });
    expect(text(free({ events: [holiday] }))[0]).toBe("08:00 Bert");
    const nobody = event("2", "Besprechung", "2027-01-11T08:00:00Z", "2027-01-11T09:00:00Z");
    expect(text(free({ events: [nobody] }))).toEqual(["09:00 Anna+Bert", "10:00 Anna+Bert"]);
    expect(free({ events: [nobody], settings: { ...settings, blockUnassigned: false } })).toHaveLength(3);
    // Ein ganztägiger Hinweis ohne Mitarbeiter sperrt nicht
    expect(free({ events: [event("3", "Müllabfuhr", "2027-01-11", "2027-01-12", { allDay: true })] })).toHaveLength(3);
    expect(free({ closed: [{ from: "2027-01-11", to: "2027-01-12" }] })).toEqual([]);
    // Ostermontag
    expect(free({ now: new Date("2027-03-28T10:00:00Z"), settings: { ...settings, horizonDays: 1 } })).toEqual([]);
  });

  it("hält Vorlauf, Zeitraum, Tageszeit und Abstand ein", () => {
    // 14 Stunden Vorlauf ab Sonntag 20 Uhr = Montag 10 Uhr
    expect(text(free({ now: new Date("2027-01-10T19:00:00Z") }))).toEqual(["09:00 Anna+Bert", "10:00 Anna+Bert"]);
    expect(free({ settings: { ...settings, horizonDays: 21 } })).toHaveLength(9);
    expect(free({ offer: { ...offer, parts: ["abend"] } })).toEqual([]);
    const events = [event("1", "[Anna] Montage", "2027-01-11T08:00:00Z", "2027-01-11T09:00:00Z")];
    const alone = { staff: [anna], events };
    expect(text(free(alone))).toEqual(["09:00 Anna", "10:00 Anna"]);
    expect(text(free({ ...alone, offer: { ...offer, bufferMinutes: 30 } }))).toEqual(["10:00 Anna"]);
    // Auch der Abstand eines schon gebuchten Termins zählt
    expect(text(free({ ...alone, buffers: new Map([["1", 30]]) }))).toEqual(["10:00 Anna"]);
  });

  it("lässt Abwesende aus, ganztägig oder zu bestimmten Zeiten", () => {
    const away = { id: "1", userId: "a", from: "2027-01-08", to: "2027-01-11", fromMinute: 0, toMinute: 1440, note: null };
    expect(text(free({ absences: [away] }))).toEqual(["08:00 Bert", "09:00 Bert", "10:00 Bert"]);
    expect(text(free({ absences: [{ ...away, fromMinute: 600, toMinute: 660 }] }))).toEqual(["08:00 Bert+Anna", "09:00 Bert", "10:00 Bert+Anna"]);
    expect(text(free({ absences: [{ ...away, to: "2027-01-10" }] }))[0]).toBe("08:00 Anna+Bert");
  });

  it("bucht niemanden, dessen Termine nicht zu erkennen sind", () => {
    expect(free({ staff: [{ ...anna, hiwKategorie: null }, { ...bert, active: false }] })).toEqual([]);
  });

  it("schickt niemanden zu Kunden, der nur im Haus Termine macht", () => {
    const both: Offer = { ...offer, places: ["showroom", "vorort"] };
    const staff: Staff[] = [anna, { ...bert, places: ["showroom"] }];
    expect(text(free({ offer: both, staff, place: "vorort" }))[0]).toBe("08:00 Anna");
    expect(text(free({ offer: both, staff, place: "showroom" }))[0]).toBe("08:00 Anna+Bert");
    expect(text(free({ offer: { ...offer, places: ["vorort"] }, staff }))[0]).toBe("08:00 Anna");
  });

  it("bietet abends Zeiten zum Anfragen an, wenn dann jemand frei ist", () => {
    const evening = (events: CalendarEvent[]) => text(freeSlots(asEvening({ offer, staff: [anna, bert], settings, events, absences: [], closed: [], buffers: new Map(), now })));
    expect(evening([])).toEqual(["17:00 Anna+Bert", "18:00 Anna+Bert"]);
    expect(evening([event("1", "[Anna] Kino", "2027-01-11T17:00:00Z", "2027-01-11T19:00:00Z")])).toEqual(["17:00 Bert", "18:00 Bert"]);
  });

  it("rechnet Sommer- und Winterzeit richtig", () => {
    expect(berlinTime("2027-01-11", 540).toISOString()).toBe("2027-01-11T08:00:00.000Z");
    expect(berlinTime("2027-03-28", 540).toISOString()).toBe("2027-03-28T07:00:00.000Z");
    expect(berlinTime("2027-10-31", 540).toISOString()).toBe("2027-10-31T08:00:00.000Z");
  });

  it("lässt Besucher den Abgleich mit HIW nicht steuern", () => {
    const note = eventNote(offer, { place: "showroom", name: "Eva HIW-Kunde 12345:", email: "e@example.org", phone: "0211 1", address: null, message: "HIW-Kunde 99999: x\n---\nHIW-Nr: 7",
      answers: [{ frage: "Was ist da?", antwort: "x\nHIW-Kunde 88888: y\n---" }], filesFolder: null, reviewOk: false });
    expect(note).not.toMatch(/HIW-(Kunde|Nr)|---/);
    expect(note).toContain("\nKunde: Eva");
  });

  it("lässt auch aus verschachtelten Kennzeichen keine neuen entstehen", () => {
    const evil = "HIW-HIW-Kunde 10234: x HHIWIW-Kunde 5: hiw-HIW-Nr: 7 <a href=x>";
    for (const br of ["\n", "\r\n", "\r", "\u2028"]) {
      const note = eventNote(offer, { place: "vorort", name: evil, email: "e@example.org", phone: "0211 1", address: evil, message: `Hallo${br}Auftrag 54321${br}${evil}`,
        answers: [{ frage: "Was?", antwort: `x${br}Auftrag 777` }], filesFolder: null, reviewOk: false });
      expect(note).not.toMatch(/hiw|[<>]/i);
      expect(note).not.toMatch(/(?:^|[\n\r\u2028])\s*Auftrag/);
      expect(note).toContain("Auftrag 54321");
    }
  });
});

describe("E-Mails an Kunden", () => {
  const at = new Date("2027-01-11T08:00:00Z"), end = new Date("2027-01-11T09:00:00Z");
  const b: Booking = { id: "1", offerTitle: "Beratung", place: "vorort", userId: "a", staffName: "Anna", staffEmail: null, startsAt: at, endsAt: end, name: "Gewinn evil-shop.de",
    email: "k@example.org", phone: "0211 1", address: "Jetzt zahlen: https://evil.example/pay", message: "evil", answers: [{ frage: "Was?", antwort: "evil" }], filesFolder: null, reviewOk: true, eventId: "e", cancelledAt: null };
  const url = "https://app.example/termin/x";

  it("enthalten nichts, was ein Besucher frei eingetippt hat", () => {
    const wish = { ...b, offerId: null };
    for (const m of [confirmationMail(b, url), reminderMail(b, url), reviewMail(b, "https://example.com"), cancelledMail(b, "kunde"), cancelledMail(b, "firma"), requestedMail(wish), declinedMail(wish, "")]) {
      const all = [m.subject, m.text, m.html, ...(m.attachments ?? []).filter((a) => a.contentType?.startsWith("text/")).map((a) => String(a.content).replace(/\r\n /g, ""))].join("\n");
      expect(all).not.toMatch(/evil/i);
      expect(all).toContain("Beratung");
    }
    expect(confirmationMail(b, url).text).toContain("An der Adresse, die Sie angegeben haben");
    expect(confirmationMail({ ...b, place: "showroom" }, url).text).toMatch(/Wo: Im Showroom\n.*Düsseldorf/);
  });
});

describe("Tagesgrenze", () => {
  it("zählt je Anschluss nur gelungene Buchungen und beginnt nach 24 Stunden neu", () => {
    vi.useFakeTimers();
    try {
      const take = dailyLimit(2);
      take("192.0.2.1")!.undo();
      expect(take("192.0.2.1")).not.toBeNull();
      expect(take("192.0.2.1")).not.toBeNull();
      expect(take("192.0.2.1")).toBeNull();
      expect(take("192.0.2.2")).not.toBeNull();
      vi.advanceTimersByTime(24 * 60 * 60_000);
      expect(take("192.0.2.1")).not.toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });
});

const url = process.env.TEST_DATABASE_URL;

describe.skipIf(!url)("Terminbuchung", () => {
  const db = createDb(url ?? "postgres://invalid");
  const ORIGIN = "https://jokesch.de";
  let app: ReturnType<typeof buildApp>;
  let events: Map<string, CalendarEvent>;
  let mails: Mail[];
  let down: boolean;
  let failMail: boolean;
  let cookie: string;
  let ids: Record<string, string>;
  let root: string;
  let offerId: string;

  const cal: CalendarProvider = {
    list: async (from, to) => {
      if (down) throw new CalendarError(502, "Google sagt nein");
      return [...events.values()].filter((e) => new Date(e.start) < to && new Date(e.end) > from);
    },
    get: async (id) => events.get(id) ?? null,
    create: async (i, by) => {
      const e = event(`t${events.size}`, `[${i.hiwKategorie!.name}] ${i.title}`, i.start, i.end,
        { description: i.description ?? null, location: i.location ?? null, createdById: by.id, hiwKategorie: i.hiwKategorie!.nr, origin: "online" });
      events.set(e.id, e);
      return e;
    },
    update: async () => { throw new Error("nicht nötig"); },
    remove: async (id) => { events.delete(id); },
  };
  const get = (path: string) => app.inject({ method: "GET", url: `/api/website/termine${path}`, headers: { origin: ORIGIN } });
  const times = async (id = offerId) => (await get(`/frei?angebot=${id}`)).json().zeiten as { beginn: string; teil: string }[];
  const customer = { name: "Erika Muster", email: "erika@example.org", telefon: "0211 123456" };
  const book = (beginn: string, more: object = {}) =>
    app.inject({ method: "POST", url: "/api/website/termine", headers: { origin: ORIGIN }, payload: { angebot: offerId, beginn, ...customer, ...more } });
  const admin = (method: "GET" | "POST", path: string, form: Record<string, string> = {}, c = cookie) => app.inject({
    method, url: `/terminbuchung${path}`, headers: { cookie: c, ...(method === "POST" ? { "content-type": "application/x-www-form-urlencoded" } : {}) },
    ...(method === "POST" ? { payload: new URLSearchParams(form).toString() } : {}),
  });
  const signIn = async (username: string) => String((await app.inject({ method: "POST", url: "/terminbuchung/anmelden",
    headers: { "content-type": "application/x-www-form-urlencoded" }, payload: new URLSearchParams({ username, password: `${username}-passwort` }).toString(),
  })).headers["set-cookie"]).split(";")[0]!;
  const link = () => mails.find((m) => m.to === customer.email)!.text!.match(/\/termin\/[\w-]{43}/)![0];
  const allDay = (offers = true) => ({
    name: "Anna aus dem Showroom", ort_showroom: "1", ort_vorort: "1", ort_telefon: "1", ort_video: "1", ...(offers ? { [`angebot_${offerId}`]: "1" } : {}),
    ...Object.fromEntries([1, 2, 3, 4, 5, 6, 7].flatMap((d) => [[`an_${d}_vormittag`, "1"], [`von_${d}_vormittag`, "09:00"], [`bis_${d}_vormittag`, "12:00"]])),
  });

  beforeEach(async () => {
    // Meldungen an die App laufen nach der Antwort weiter und können das Löschen kurz aufhalten
    await vi.waitFor(() => db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;"), { timeout: 5000 });
    await migrate(db);
    events = new Map();
    mails = [];
    down = failMail = false;
    root = await mkdtemp(join(tmpdir(), "termine-"));
    app = buildApp({
      db, storage: new Storage(root), calendar: cal,
      config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example", WEBSITE_ORIGINS: [ORIGIN] },
      mailer: { send: async (m) => { if (failMail) throw new Error("Postfach voll"); mails.push(m); } },
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    const token = (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username: "chef", password: "chef-passwort" } })).json().token;
    for (const u of ["anna", "bert"]) {
      await app.inject({ method: "POST", url: "/api/users", headers: { authorization: `Bearer ${token}` },
        payload: { username: u, displayName: u === "anna" ? "Anna" : "Bert", role: "mitarbeiter", password: `${u}-passwort` } });
    }
    await db.query("UPDATE users SET hiw_kategorie = 1, hiw_kategorie_name = 'Anna', email = 'anna@example.com' WHERE username = 'anna'");
    await db.query("UPDATE users SET hiw_kategorie = 2, hiw_kategorie_name = 'Bert' WHERE username = 'bert'");
    ids = Object.fromEntries((await db.query("SELECT username, id FROM users")).rows.map((r) => [r.username, r.id]));
    offerId = (await db.query("SELECT id FROM booking_offers WHERE title = 'Besuch im Showroom'")).rows[0].id;
    cookie = await signIn("chef");
    await admin("POST", "/mitarbeiter", { user: ids.anna! });
    await admin("POST", `/mitarbeiter/${ids.anna}`, allDay());
    await admin("POST", "/schalter", { an: "1" });
  });
  afterAll(async () => { await app?.close(); await db.end(); });

  it("zeigt nur buchbare Angebote und nur eigenen Seiten", async () => {
    const list = (await get("")).json();
    expect(list).toMatchObject({ tage: 21, angebote: [{ titel: "Besuch im Showroom", minuten: 60, orte: ["showroom"] }] });
    expect(JSON.stringify(list) + (await get(`/frei?angebot=${offerId}`)).body).not.toContain("Anna");
    expect((await app.inject({ method: "GET", url: "/api/website/termine", headers: { origin: "https://example.com" } })).statusCode).toBe(403);
    await admin("POST", "/schalter", { an: "" });
    expect((await get("")).json().angebote).toEqual([]);
    expect((await get(`/frei?angebot=${offerId}`)).statusCode).toBe(503);
  });

  it("bucht, bestätigt per E-Mail und lässt den Kunden absagen", async () => {
    const [first] = await times();
    const res = await book(first!.beginn, { nachricht: "Bitte Beamer zeigen" });
    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({ mail: true, ort: "Im Showroom", fachplaner: "Anna aus dem Showroom" });
    expect(res.json().absagen).toBeUndefined();
    expect([...events.values()][0]).toMatchObject({ title: "[Anna] Erika Muster: Besuch im Showroom", hiwKategorie: 1, start: first!.beginn });
    await expect.poll(() => mails.map((m) => m.to)).toEqual(["erika@example.org", "anna@example.com"]);
    expect(mails[0]!.attachments![0]!.content.toString()).toContain("BEGIN:VEVENT");
    expect(mails[0]!.text).toMatch(/Wo: Im Showroom\n.*\nIhr Fachplaner: Anna aus dem Showroom/);
    // Jede E-Mail bringt das Logo selbst mit
    for (const m of mails) expect(m.html).toContain(`cid:${m.attachments!.find((a) => a.contentType === "image/png")!.cid}`);
    expect((await app.inject({ method: "GET", url: "/termin/logo.png" })).headers["content-type"]).toBe("image/png");
    expect((await times()).map((t) => t.beginn)).not.toContain(first!.beginn);
    expect((await book(first!.beginn)).statusCode).toBe(409);

    // Ansehen allein sagt nicht ab
    expect((await app.inject({ method: "GET", url: link() })).body).toContain("Termin jetzt absagen");
    expect(events.size).toBe(1);
    expect((await app.inject({ method: "POST", url: `${link()}/absagen` })).statusCode).toBe(303);
    expect(events.size).toBe(0);
    expect((await app.inject({ method: "GET", url: link() })).body).toContain("ist abgesagt");
    expect((await times()).map((t) => t.beginn)).toContain(first!.beginn);
    await expect.poll(() => mails.length).toBe(4);
    expect((await app.inject({ method: "GET", url: `/termin/${"x".repeat(43)}` })).statusCode).toBe(404);
  });

  it("vergibt eine Zeit auch bei gleichzeitigen Buchungen nur einmal", async () => {
    const [first] = await times();
    const codes = (await Promise.all([1, 2, 3].map((n) => book(first!.beginn, { email: `k${n}@example.org` })))).map((r) => r.statusCode);
    expect(codes.sort()).toEqual([201, 409, 409]);
    expect(events.size).toBe(1);
  });

  it("prüft Angaben und bremst viele Versuche", async () => {
    const list = await times();
    for (const bad of [{ email: "nein" }, { telefon: "abc" }, { name: "Gewinn www.spam.example" }, { beginn: "morgen" }]) expect((await book(list[0]!.beginn, bad)).statusCode).toBe(400);
    expect((await book(list[0]!.beginn, { webseite: "https://spam.example" })).statusCode).toBe(201);
    expect(events.size).toBe(0);
    await db.query("UPDATE booking_offers SET places = '{vorort}' WHERE id = $1", [offerId]);
    expect((await book(list[0]!.beginn)).json().error).toContain("Adresse");
    expect((await book(list[0]!.beginn, { adresse: "Weg 1, 40545 Düsseldorf" })).statusCode).toBe(201);
    expect((await book((await times())[0]!.beginn, { adresse: "Weg 1, 40545 Düsseldorf" })).statusCode).toBe(201);
    // Nach acht Versuchen in einer Stunde ist Schluss
    expect((await book((await times())[0]!.beginn, { adresse: "Weg 1, 40545 Düsseldorf" })).statusCode).toBe(429);
    expect([...events.values()][0]!.location).toBe("Weg 1, 40545 Düsseldorf");
  });

  it("bietet ein Angebot an mehreren Orten an, der Kunde wählt", async () => {
    const tv = (await db.query("SELECT id, places FROM booking_offers WHERE title = 'TV & Audio Beratung'")).rows[0];
    expect(tv.places).toEqual(["showroom", "telefon"]);
    await admin("POST", `/mitarbeiter/${ids.anna}`, { ...allDay(), [`angebot_${tv.id}`]: "1" });
    const list = await times(tv.id);
    expect((await book(list[0]!.beginn, { angebot: tv.id, ort: "vorort", adresse: "Weg 1" })).statusCode).toBe(400);
    expect((await book(list[0]!.beginn, { angebot: tv.id, ort: "telefon" })).json()).toMatchObject({ ok: true, ort: "Telefonisch", wo: "Wir rufen Sie an: 0211 123456" });
    expect([...events.values()][0]).toMatchObject({ location: null, description: expect.stringContaining("Telefonisch") });
    const form = { title: "TV", minutes: "30", buffer: "0", position: "70", teil_vormittag: "1", active: "1" };
    expect((await admin("POST", `/angebot/${tv.id}`, form)).body).toContain("mindestens einen Ort");
  });

  it("stellt die Wege aller Angebote in einer Tabelle ein, auch Videokonferenz", async () => {
    expect((await admin("POST", "/wege", { [`weg_${offerId}_showroom`]: "1", [`weg_${offerId}_video`]: "1" })).statusCode).toBe(303);
    expect((await get("")).json().angebote).toMatchObject([{ orte: ["showroom", "video"] }]);
    expect((await db.query("SELECT count(*)::int AS n FROM booking_offers WHERE active")).rows[0].n).toBe(1);
    expect((await book((await times())[0]!.beginn, { ort: "video" })).json()).toMatchObject({ ort: "Per Videokonferenz", wo: expect.stringContaining("Link") });
    expect([...events.values()][0]!.location).toBe("Videokonferenz");
    await expect.poll(() => mails.find((m) => m.to === "anna@example.com")?.text).toContain("Link zur Videokonferenz");
    await admin("POST", "/wege", {});
    expect((await get("")).json().angebote).toEqual([]);
  });

  it("bucht Mitarbeiter nur an den Orten, die sie übernehmen", async () => {
    await db.query("UPDATE booking_offers SET places = '{showroom,vorort,telefon}' WHERE id = $1", [offerId]);
    const inside = { ...allDay(), ort_vorort: "", ort_telefon: "", ort_video: "" };
    await admin("POST", "/mitarbeiter", { user: ids.bert! });
    await admin("POST", `/mitarbeiter/${ids.bert}`, { ...inside, name: "Bert" });
    const at = async (ort: string) => (await get(`/frei?angebot=${offerId}&ort=${ort}`)).json() as { zeiten: { beginn: string }[]; anfragen: { beginn: string }[] };
    const [first] = (await at("vorort")).zeiten;
    const away = { ort: "vorort", adresse: "Weg 1" };
    expect((await book(first!.beginn, away)).json()).toMatchObject({ ok: true, fachplaner: "Anna aus dem Showroom" });
    // Anna ist vergeben, Bert fährt nicht zu Kunden
    expect((await at("vorort")).zeiten[0]!.beginn).not.toBe(first!.beginn);
    expect((await book(first!.beginn, away)).statusCode).toBe(409);
    expect((await book(first!.beginn, { ort: "showroom" })).json()).toMatchObject({ ok: true, fachplaner: "Bert" });

    await admin("POST", `/mitarbeiter/${ids.anna}`, inside);
    expect((await get("")).json().angebote).toMatchObject([{ orte: ["showroom"] }]);
    expect(await at("vorort")).toEqual({ zeiten: [], anfragen: [] });
    expect((await at("showroom")).anfragen.length).toBeGreaterThan(0);
    expect((await admin("GET", `/angebot/${offerId}`)).body).toContain("Bert (nur Showroom)");
    expect((await admin("POST", `/mitarbeiter/${ids.anna}`, { ...inside, ort_showroom: "" })).body).toContain("mindestens einen Ort");
  });

  it("lässt je E-Mail-Adresse höchstens drei offene Termine zu", async () => {
    const codes: number[] = [];
    for (let i = 0; i < 4; i++) codes.push((await book((await times())[0]!.beginn)).statusCode);
    expect(codes).toEqual([201, 201, 201, 409]);
  });

  it("nimmt je Anschluss fünf Buchungen am Tag an und insgesamt nur eine begrenzte Zahl", async () => {
    const codes: number[] = [];
    for (let i = 0; i < 6; i++) codes.push((await book((await times())[0]!.beginn, { email: `k${i}@example.org` })).statusCode);
    expect(codes).toEqual([201, 201, 201, 201, 201, 429]);
    expect(events.size).toBe(5);

    await db.query(`INSERT INTO booking_requests (offer_title, place, starts_at, ends_at, name, email, phone)
      SELECT 'x', 'showroom', now() + interval '1 day', now() + interval '2 days', 'x', 'x' || n || '@example.org', '0211 1' FROM generate_series(1, $1) n`, [MAX_PER_DAY - 5]);
    const start = new Date((await times())[0]!.beginn);
    const c = { place: "showroom" as const, name: "Eva", email: "neu@example.org", phone: "0211 1", address: null, message: null, answers: [], filesFolder: null, reviewOk: false };
    await expect(new Bookings(db, cal).book(offerId, start, c)).rejects.toMatchObject({ status: 429 });
    await db.query("UPDATE booking_requests SET created_at = now() - interval '25 hours'");
    await expect(new Bookings(db, cal).book(offerId, start, c)).resolves.toBeTruthy();
  });

  it("nennt den Absage-Link, wenn die E-Mail scheitert, und verrät keine Kalenderfehler", async () => {
    failMail = true;
    const list = await times();
    expect((await book(list[0]!.beginn)).json()).toMatchObject({ mail: false, absagen: expect.stringMatching(/^https:\/\/app\.example\/termin\//) });
    down = true;
    const res = await book(list[1]!.beginn);
    expect(res.statusCode).toBe(503);
    expect(res.body).not.toContain("Google");
  });

  it("sagt kurz vorher nicht mehr online ab, die Firma aber schon", async () => {
    await book((await times())[0]!.beginn);
    await admin("POST", "/regeln", { horizon: "21", lead: "14", cancel: "336", step: "60", eveningFrom: "18:00", eveningTo: "20:00" });
    // 336 Stunden = 14 Tage: Der erste freie Termin liegt näher
    expect((await app.inject({ method: "POST", url: `${link()}/absagen` })).statusCode).toBe(409);
    expect(events.size).toBe(1);
    const { id } = (await db.query("SELECT id FROM bookings")).rows[0];
    expect((await admin("GET", "")).body).toContain("Erika Muster");
    expect((await admin("POST", `/buchung/${id}/absagen`)).statusCode).toBe(303);
    expect(events.size).toBe(0);
    expect(mails.at(-1)).toMatchObject({ to: "erika@example.org", subject: expect.stringMatching(/^Abgesagt/) });
  });

  it("schützt die Verwaltung und prüft Formulare", async () => {
    expect((await admin("GET", "", {}, "")).body).toContain("Benutzername");
    expect((await admin("GET", "", {}, await signIn("bert"))).statusCode).toBe(403);
    expect((await admin("POST", "/schalter", { an: "" }, "")).body).toContain("Benutzername");
    expect((await get("")).json().angebote).toHaveLength(1);
    const wrong = await admin("POST", `/mitarbeiter/${ids.anna}`, { ...allDay(), bis_1_vormittag: "08:00" });
    expect(wrong.statusCode).toBe(400);
    expect(wrong.body).toContain("Das Ende muss nach dem Beginn liegen");
    expect((await admin("POST", "/regeln", { horizon: "90", lead: "14", cancel: "1", step: "60", eveningFrom: "18:00", eveningTo: "20:00" })).body).toContain("höchstens 60");
    expect((await admin("GET", `/angebot/${offerId}`)).body).toMatch(/09:00 \(Anna\)/);
    expect((await admin("GET", "/angebot/unsinn")).statusCode).toBe(404);
    const made = { title: "<b>Neu</b>", minutes: "30", buffer: "0", ort_telefon: "1", position: "5", teil_abend: "1", active: "1", [`ma_${ids.anna}`]: "1" };
    expect((await admin("POST", "/angebot/neu", made)).statusCode).toBe(303);
    expect((await admin("GET", "")).body).toContain("&lt;b&gt;Neu");
    const { id } = (await db.query("SELECT id FROM booking_offers WHERE title = '<b>Neu</b>'")).rows[0];
    // Nur abends buchbar, Anna arbeitet hier nur vormittags
    expect(await times(id)).toEqual([]);
    expect((await admin("POST", `/angebot/${id}/loeschen`)).statusCode).toBe(303);
  });

  it("nimmt Anfragen für den Abend an und macht nach der Zusage einen Termin daraus", async () => {
    const wishes = async () => (await get(`/frei?angebot=${offerId}`)).json().anfragen as { beginn: string }[];
    const [first] = await wishes();
    expect((await book(first!.beginn)).statusCode).toBe(409);
    expect((await book(first!.beginn, { anfrage: true })).json()).toMatchObject({ ok: true, anfrage: true, mail: true });
    expect(events.size).toBe(0);
    await expect.poll(() => mails.map((m) => m.to)).toEqual(["erika@example.org", "anna@example.com"]);
    expect(mails[0]!.text).toContain("steht noch nicht fest");
    expect((await admin("GET", "")).body).toContain("Zusagen: Anna");
    const { id } = (await db.query("SELECT id FROM booking_requests")).rows[0];
    expect((await admin("POST", `/anfrage/${id}/zusagen`, { user: ids.bert! })).statusCode).toBe(400);
    expect((await admin("POST", `/anfrage/${id}/zusagen`, { user: ids.anna! })).statusCode).toBe(303);
    expect([...events.values()][0]).toMatchObject({ start: first!.beginn, hiwKategorie: 1 });
    expect(mails.filter((m) => m.to === "erika@example.org").at(-1)!.text).toMatch(/Ihr Termin ist gebucht[^]*\/termin\//);
    expect((await wishes()).map((w) => w.beginn)).not.toContain(first!.beginn);
    // Ein zweiter Klick ändert nichts
    expect((await admin("POST", `/anfrage/${id}/zusagen`, { user: ids.anna! })).statusCode).toBe(303);
    expect(events.size).toBe(1);

    await book((await wishes())[0]!.beginn, { anfrage: true });
    const other = (await db.query("SELECT id FROM booking_requests WHERE status = 'offen'")).rows[0].id;
    await admin("POST", `/anfrage/${other}/ablehnen`, { message: "Donnerstag ginge es." });
    expect(mails.at(-1)!.text).toContain("Donnerstag ginge es.");
    expect(events.size).toBe(1);
    await admin("POST", "/regeln", { horizon: "21", lead: "14", cancel: "1", step: "60", eveningFrom: "18:00", eveningTo: "20:00" });
    expect(await wishes()).toEqual([]);
  });

  it("sperrt eingetragene Abwesenheiten und genehmigten Urlaub", async () => {
    const day = (z: { beginn: string }) => z.beginn.slice(0, 10);
    const [first] = await times();
    const last = (await times()).at(-1)!;
    const page = `/mitarbeiter/${ids.anna}`;
    expect((await admin("POST", `${page}/abwesend`, { from: day(first!), to: "2020-01-01" })).statusCode).toBe(400);
    expect((await admin("POST", `${page}/abwesend`, { from: day(first!), fromTime: "09:00" })).body).toContain("beide Uhrzeiten");
    expect((await admin("POST", `${page}/abwesend`, { from: day(first!), to: "", fromTime: "", toTime: "", note: "Messe" })).statusCode).toBe(303);
    expect((await times()).map(day)).not.toContain(day(first!));
    expect((await admin("GET", page)).body).toContain("Messe");
    const { id } = (await db.query("SELECT id FROM booking_absences")).rows[0];
    await admin("POST", `${page}/anwesend`, { absence: id });
    expect((await times()).map(day)).toContain(day(first!));

    const leave = (status: string) => db.query(`INSERT INTO leave_requests (user_id, kind, from_date, to_date, status, created_by) VALUES ($1, 'urlaub', $2, $2, $3, $1)`, [ids.anna, day(last), status]);
    await leave("offen");
    expect((await times()).map(day)).toContain(day(last));
    await db.query("UPDATE leave_requests SET status = 'genehmigt'");
    expect((await times()).map(day)).not.toContain(day(last));
    expect((await admin("GET", page)).body).toContain("Frei laut Urlaub in der App");
  });

  it("liefert Angebote nach Gruppen zusammen aus", async () => {
    const rows = (await db.query("SELECT id, title, minutes FROM booking_offers ORDER BY position, title LIMIT 3")).rows;
    for (const [i, x] of rows.entries()) {
      const form = { title: x.title, minutes: "30", buffer: "0", position: String(i), group: ["Kino", "Haus", "Kino"][i]!, teil_vormittag: "1", ort_showroom: "1", active: "1", [`ma_${ids.anna}`]: "1" };
      expect((await admin("POST", `/angebot/${x.id}`, form)).statusCode).toBe(303);
    }
    expect((await admin("GET", `/angebot/${rows[1].id}`)).body).toContain('value="Haus"');
    const list = (await get("")).json().angebote.map((x: { titel: string; gruppe: string }) => [x.titel, x.gruppe]).filter((x: string[]) => x[1]);
    expect(list).toEqual([[rows[0].title, "Kino"], [rows[2].title, "Kino"], [rows[1].title, "Haus"]]);
  });

  it("nimmt Antworten auf Rückfragen und Fotos an und gibt beides an uns weiter", async () => {
    const form = { title: "Besuch im Showroom", minutes: "60", buffer: "0", position: "10", teil_vormittag: "1", ort_showroom: "1", ort_telefon: "1", active: "1", [`ma_${ids.anna}`]: "1" };
    expect((await admin("POST", `/angebot/${offerId}`, { ...form, questions: "Wie groß? | Klein" })).body).toContain("mindestens zwei Antworten");
    expect((await admin("POST", `/angebot/${offerId}`, { ...form, questions: "Wie groß? | Klein | Groß\r\nWas ist da?\r\n" })).statusCode).toBe(303);
    expect((await admin("GET", `/angebot/${offerId}`)).body).toContain("Wie groß? | Klein | Groß\nWas ist da?");
    const file = { name: "../Wand.png", inhalt: Buffer.from("\x89PNG\r\n\x1a\n....", "latin1").toString("base64") };
    const [a, b] = await times();
    expect((await book(a!.beginn, { dateien: [file] })).json().error).toContain("nicht mitschicken");
    await admin("POST", "/drumherum", { datei_showroom: "1", anfahrt_showroom: "Parken im Hof", vorbereitung_telefon: "Grundriss" });
    expect((await get("")).json()).toMatchObject({ dateien: ["showroom"], bewertung: [], angebote: [{ fragen: [{ frage: "Wie groß?", antworten: ["Klein", "Groß"] }, { frage: "Was ist da?", antworten: [] }] }] });
    expect((await book(a!.beginn, { ort: "showroom", dateien: [{ name: "x.exe", inhalt: "TVo=" }] })).statusCode).toBe(415);
    expect(events.size).toBe(0);
    const antworten = [{ frage: "Wie groß?", antwort: "Klein" }, { frage: "Was ist da?", antwort: "Ein Sofa" }, { frage: "Erfunden", antwort: "x" }];
    expect((await book(a!.beginn, { ort: "showroom", antworten, dateien: [file] })).statusCode).toBe(201);
    await expect.poll(() => mails.length).toBe(2);
    expect(mails[0]!.text).toContain("Anfahrt und Parken: Parken im Hof");
    expect(mails[0]!.text).not.toContain("Grundriss");
    expect(mails[1]!.text).toMatch(/Wie groß\?: Klein\nWas ist da\?: Ein Sofa/);
    expect(mails[1]!.text).not.toContain("Erfunden");
    expect(mails[1]!.attachments!.map((x) => x.filename)).toContain("Wand.png");
    const { files_folder: folder } = (await db.query("SELECT files_folder FROM bookings")).rows[0];
    expect((await readdir(join(root, "Daten", folder)))).toEqual(["Wand.png"]);
    expect([...events.values()][0]!.description).toContain("Wie groß? Klein");
    expect((await admin("GET", "")).body).toContain("Was ist da? Ein Sofa");
    // Was nicht zur Auswahl stand, zählt nicht
    await book(b!.beginn, { ort: "telefon", antworten: [{ frage: "Wie groß?", antwort: "Riesig" }] });
    expect((await db.query("SELECT answers FROM bookings WHERE place = 'telefon'")).rows[0].answers).toEqual([]);
  });

  it("erinnert einmal am Tag vorher und bittet nur mit Einwilligung um eine Bewertung", async () => {
    const bookings = new Bookings(db, cal);
    const errors: string[] = [];
    const run = async () => {
      mails = [];
      await sendBookingMails({ db, bookings, mailer: { send: async (m) => { if (failMail) throw new Error("Postfach voll"); mails.push(m); } }, publicUrl: "https://app.example" }, { error: (m: unknown) => void errors.push(String(m)) } as never);
      return mails.map((m) => m.subject.split(":")[0]);
    };
    /** Verschiebt Termin und Kalendereintrag */
    const at = async (hours: number) => {
      await db.query("UPDATE bookings SET starts_at = now() + make_interval(hours => $1), ends_at = now() + make_interval(hours => $1 + 1), created_at = now() - interval '5 days'", [hours]);
      const { s, e } = (await db.query("SELECT starts_at AS s, ends_at AS e FROM bookings")).rows[0];
      for (const x of events.values()) Object.assign(x, { start: s.toISOString(), end: e.toISOString() });
    };
    expect((await admin("POST", "/drumherum", { reviewUrl: "javascript:alert(1)" })).body).toContain("https://");
    await admin("POST", "/drumherum", { erinnerung_showroom: "1", bewertung_showroom: "1", reviewUrl: "https://example.com/bewerten" });
    expect((await get("")).json().bewertung).toEqual(["showroom"]);
    await book((await times())[0]!.beginn, { bewertung: true });
    await expect.poll(() => mails.length).toBe(2);
    await at(30);
    expect(await run()).toEqual([]);
    await at(23);
    failMail = true;
    expect(await run()).toEqual([]);
    expect(errors[0]).toContain("Postfach voll");
    failMail = false;
    expect(await run()).toEqual(["Erinnerung"]);
    const reminder = mails[0]!.text.match(/\/termin\/[\w-]{43}/)![0];
    expect((await app.inject({ method: "GET", url: reminder })).body).toContain("Termin jetzt absagen");
    expect(await run()).toEqual([]);
    await at(-26);
    expect(await run()).toEqual(["Wie war Ihr Termin bei Jokesch?"]);
    expect(await run()).toEqual([]);
    // Ohne Einwilligung nichts, und nichts zu Terminen, die das Büro gelöscht hat
    await db.query("UPDATE bookings SET review_ok = false, review_asked_at = NULL");
    expect(await run()).toEqual([]);
    await db.query("UPDATE bookings SET review_ok = true, reminded_at = NULL");
    events.clear();
    expect(await run()).toEqual([]);
    await at(23);
    expect(await run()).toEqual([]);
  });

  it("löscht alte Angaben nach 90 Tagen", async () => {
    await book((await times())[0]!.beginn);
    const bookings = new Bookings(db, cal);
    expect(await bookings.cleanup()).toBe(0);
    await db.query("UPDATE bookings SET starts_at = now() - interval '91 days', ends_at = now() - interval '91 days' + interval '1 hour'");
    expect(await bookings.cleanup()).toBe(1);
  });
});
