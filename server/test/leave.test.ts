import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import type { CalendarEvent, CalendarProvider } from "../src/calendar.js";
import { checkCalendar } from "../src/calendar-watch.js";
import { createDb } from "../src/db.js";
import { dueReminders } from "../src/leave.js";
import { eventTitle, LeaveCalendar } from "../src/leave-calendar.js";
import { accountOf, addDays, countDays, eachDay, holidays, type LeavePerson, type LeavePeriod } from "../src/leave-days.js";
import { migrate } from "../src/migrate.js";
import { News } from "../src/news.js";
import { berlinDay } from "../src/overtime.js";
import { Storage } from "../src/storage.js";

const period = (from: string, to = from, more: Partial<LeavePeriod> = {}): LeavePeriod =>
  ({ from, to, portion: "ganz", minutes: null, firstHalf: false, lastHalf: false, ...more });

describe("Rechnen mit Urlaubstagen", () => {
  const person = (more: Partial<LeavePerson> = {}): LeavePerson => ({
    userId: "u", userName: "U", active: true, entryDate: null, exitDate: null, years: [], workdays: [], corrections: [], requests: [], timeOff: {}, ...more,
  });
  const ferien = (from: string, to: string) => ({ id: "f", kind: "ferien" as const, name: "Betriebsferien", from, to });

  it("kennt die Feiertage in NRW", () => {
    expect([...holidays(2027).keys()].sort()).toEqual(["2027-01-01", "2027-03-26", "2027-03-29", "2027-05-01", "2027-05-06", "2027-05-17",
      "2027-05-27", "2027-10-03", "2027-11-01", "2027-12-25", "2027-12-26"]);
    expect(holidays(2026).get("2026-04-03")).toBe("Karfreitag");
    expect(holidays(2038).get("2038-04-26")).toBe("Ostermontag");
  });

  it("zählt nur Arbeitstage, halbe Tage und Stunden", () => {
    // Christi Himmelfahrt 2027 ist am Donnerstag, 6. Mai
    expect(countDays(person(), [], period("2027-05-03", "2027-05-09"))).toMatchObject({ total: 4, freeDays: 2, holidays: ["Christi Himmelfahrt"] });
    expect(countDays(person(), [], period("2027-05-03", "2027-05-07", { firstHalf: true, lastHalf: true })).total).toBe(3);
    expect(countDays(person(), [], period("2027-05-03", "2027-05-03", { portion: "vormittag" })).total).toBe(0.5);
    expect(countDays(person(), [], period("2027-05-03", "2027-05-03", { portion: "stunden", minutes: 120 })).total).toBe(0.25);
    expect(countDays(person(), [ferien("2027-05-04", "2027-05-05")], period("2027-05-03", "2027-05-07"))).toMatchObject({ total: 2, closureDays: 2 });
    // neue Arbeitstage gelten erst ab ihrem Datum
    const p = person({ workdays: [{ from: "2027-06-01", days: [1, 2] }] });
    expect(countDays(p, [], period("2027-05-31", "2027-06-11")).days.map((d) => d.date)).toEqual(["2027-05-31", "2027-06-01", "2027-06-07", "2027-06-08"]);
  });

  it("rechnet das Konto über den Jahreswechsel und mit Betriebsferien", () => {
    const urlaub = { kind: "urlaub" as const, status: "genehmigt" as const };
    const p = person({
      years: [{ year: 2027, claim: 28, carry: 3 }], corrections: [{ year: 2027, days: -1 }],
      requests: [{ ...urlaub, ...period("2027-01-04", "2027-01-05") }, { ...urlaub, ...period("2027-12-20", "2028-01-04") },
        { ...urlaub, status: "offen", ...period("2027-02-15") }],
    });
    const closed = [ferien("2027-12-27", "2027-12-31"), { ...ferien("2027-12-30", "2028-01-03") }];
    // 20.–24.12. geplant (5) und 27.–31.12. Betriebsferien (5), der doppelt eingetragene Tag zählt einmal
    expect(accountOf(p, closed, 2027, "2027-01-11")).toMatchObject({ claim: 28, carry: 3, corrections: -1, taken: 2, planned: 10, closureDays: 5, open: 1, rest: 18 });
    // Anspruch gilt weiter, der Übertrag steht erst mit Jahresbeginn fest
    expect(accountOf(p, closed, 2028, "2027-01-11")).toMatchObject({ claim: 28, claimInherited: true, carry: 0, planned: 2 });
    expect(accountOf(p, closed, 2028, "2028-01-02")).toMatchObject({ carry: 18, carryAutomatic: true, rest: 44 });
    expect(accountOf(person(), closed, 2027, "2027-01-11")).toMatchObject({ claim: null, rest: -5 });
    // nach dem Austritt und bei Überstundenabbau kosten Betriebsferien nichts
    expect(accountOf(person({ exitDate: "2027-12-28", timeOff: { "2027-12-27": 480 } }), closed, 2027, "2027-01-11").closureDays).toBe(1);
  });

  it("nennt im Kalender nur Urlaub beim Namen", () => {
    expect(eventTitle({ kind: "urlaub", ...period("2027-05-03") })).toBe("Urlaub");
    expect(eventTitle({ kind: "sonderurlaub", ...period("2027-05-03", "2027-05-03", { portion: "vormittag" }) })).toBe("abwesend, vormittags");
    expect(eventTitle({ kind: "ueberstunden", ...period("2027-05-03", "2027-05-03", { portion: "stunden", minutes: 150 }) })).toBe("abwesend, 2,5 Std.");
    expect(eventTitle({ kind: "urlaub", ...period("2027-05-03", "2027-05-05", { firstHalf: true, lastHalf: true }) }).length).toBeLessThanOrEqual(40);
  });
});

const url = process.env.TEST_DATABASE_URL;

describe.skipIf(!url)("Urlaub", () => {
  const db = createDb(url ?? "postgres://invalid");
  const tokens: Record<string, string> = {};
  const ids: Record<string, string> = {};
  let app: ReturnType<typeof buildApp>;
  let root: string;
  let news: News;
  let leaveCalendar: LeaveCalendar;
  let events: Map<string, CalendarEvent>;
  let offline: boolean;
  let created: number;
  const cal: CalendarProvider = {
    list: async (from, to) => [...events.values()].filter((e) => new Date(e.start) < to && new Date(e.end) > from),
    get: async (id) => events.get(id) ?? null,
    create: async (i, by) => {
      if (offline) throw new Error("Google aus");
      const e: CalendarEvent = {
        id: `app${++created}`, title: i.hiwKategorie ? `[${i.hiwKategorie.name}] ${i.title}` : i.title, start: i.start, end: i.end, allDay: !!i.allDay, location: null,
        description: i.description ?? null, createdBy: by.name, createdById: by.id, hiwNr: null, hiwKategorie: i.hiwKategorie?.nr ?? null, colorId: null, origin: "online", htmlLink: null,
      };
      events.set(e.id, e);
      return e;
    },
    update: async (id, i) => {
      const e = { ...events.get(id)!, ...i } as unknown as CalendarEvent;
      events.set(id, e);
      return e;
    },
    remove: async (id) => { events.delete(id); },
  };

  // Drei Werktage hintereinander ohne Feiertag, weit genug in der Zukunft und im nächsten Jahr
  const Y = Number(berlinDay(new Date()).slice(0, 4)) + 1;
  const free = (from: string) => eachDay(from, addDays(from, 20)).find((d) => new Date(`${d}T00:00:00Z`).getUTCDay() === 1)!;
  const MON = free(`${Y}-02-01`);
  const LATER = free(`${Y}-08-01`);

  const call = (user: string, method: string, p: string, payload?: unknown) =>
    app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });
  const ok = async (user: string, method: string, p: string, payload?: unknown) => {
    const r = await call(user, method, p, payload);
    expect([r.statusCode, r.statusCode < 300 ? "" : r.body]).toEqual([expect.any(Number), ""]);
    return r.json();
  };
  const ask = (user: string, body: { from: string; to?: string; [k: string]: unknown }) =>
    ok(user, "POST", "/leave", { kind: "urlaub", to: body.from, ...body });
  const decide = (user: string, r: { id: string; version: number }, status: string, reason?: string) =>
    call(user, "POST", `/leave/requests/${r.id}/decision`, { status, reason, version: r.version });
  const account = async (user: string, year = Y) => (await ok(user, "GET", `/leave?year=${year}`)).account;
  const master = (more: object = {}) => ({
    year: Y, claim: 28, carry: 2, days: [1, 2, 3, 4, 5], daysFrom: berlinDay(new Date()), entryDate: null, exitDate: null, ...more,
  });
  const settle = async () => { await leaveCalendar.idle(); await news.idle(); };

  beforeEach(async () => {
    await news?.idle();
    await leaveCalendar?.idle();
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    events = new Map();
    offline = false;
    created = 0;
    news = new News(db, null, (m) => { throw new Error(m); });
    leaveCalendar = new LeaveCalendar(db, cal, () => {});
    app = buildApp({ db, storage: new Storage(root), calendar: cal, news, leaveCalendar, config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: undefined } });
    await ensureAdmin(db, "chef", "chef-passwort");
    const login = async (u: string) => {
      const s = (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username: u, password: `${u}-passwort` } })).json();
      tokens[u] = s.token;
      ids[u] = s.user.id;
    };
    await login("chef");
    // lena und tim = Mitarbeiter, wim = Werkstattleiter, bea = Buchhaltung
    for (const u of ["lena", "tim", "wim", "bea"]) {
      await ok("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role: u === "wim" ? "werkstattleiter" : "mitarbeiter", password: `${u}-passwort` });
      await login(u);
    }
    await ok("chef", "PATCH", `/users/${ids.bea}`, { canBookTimeOff: true, canManageLeave: true });
    for (const u of ["lena", "tim", "wim", "bea", "chef"]) await ok("chef", "PUT", `/leave/accounts/${ids[u]}`, master());
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  it("beantragt, genehmigt und zieht erst dann vom Konto ab", async () => {
    const check = await ok("lena", "POST", "/leave/check", { kind: "urlaub", from: MON, to: addDays(MON, 6) });
    expect(check).toMatchObject({ days: 5, freeDays: 2, restAfter: [{ year: Y, rest: 25 }], stops: [], warnings: [] });
    const r = await ask("lena", { from: MON, to: addDays(MON, 6), note: "Skifahren" });
    expect(r).toMatchObject({ status: "offen", days: 5, overtimeMinutes: null, userName: "LENA", version: 1 });
    expect(await account("lena")).toMatchObject({ rest: 30, open: 5, planned: 0 });
    for (const [u, count] of [["chef", 1], ["wim", 0], ["bea", 0], ["lena", 0]] as const) {
      expect((await ok(u, "GET", "/leave/pending")).count).toBe(count);
    }
    await settle();
    expect((await ok("chef", "GET", "/news")).items[0]).toMatchObject({ kind: "antraege", ref: "urlaub", count: 1, body: "LENA" });

    expect((await decide("wim", r, "genehmigt")).statusCode).toBe(403);
    expect((await decide("chef", r, "abgelehnt")).statusCode).toBe(400);
    expect((await decide("chef", { ...r, version: 9 }, "genehmigt")).statusCode).toBe(409);
    expect((await decide("chef", r, "genehmigt")).json()).toMatchObject({ status: "genehmigt", decidedByName: "chef" });
    expect(await account("lena")).toMatchObject({ rest: 25, open: 0, planned: 5 });
    await settle();
    expect((await ok("lena", "GET", "/news")).items).toMatchObject([{ kind: "urlaub", ref: r.id, title: "Antrag genehmigt" }]);
    const detail = await ok("lena", "GET", `/leave/requests/${r.id}`);
    expect(detail.log.map((l: { actorName: string }) => l.actorName)).toEqual(["chef", "LENA"]);
    expect(detail).toMatchObject({ own: true, mayDecide: false, mayRequestCancel: true, mayWithdraw: false });
    expect((await call("tim", "GET", `/leave/requests/${r.id}`)).statusCode).toBe(404);
  });

  it("weist Anträge ab, die nicht gehen", async () => {
    await ask("lena", { from: MON });
    await ok("chef", "POST", "/leave/blocks", { kind: "sperre", name: "Inventur", from: addDays(MON, 14), to: addDays(MON, 18) });
    const stop = async (body: object) => (await call("lena", "POST", "/leave", { kind: "urlaub", ...body })).json().error as string;
    const day = (from: string, more = {}) => ({ from, to: from, ...more });
    expect(await stop(day(addDays(berlinDay(new Date()), -3)))).toContain("Vergangenheit");
    expect(await stop(day(MON))).toContain("Überschneidet sich");
    expect(await stop(day(addDays(MON, 5)))).toContain("kein Arbeitstag");
    expect(await stop(day(addDays(MON, 15)))).toContain("Inventur");
    expect(await stop({ from: LATER, to: addDays(LATER, 60) })).toContain("So viel Resturlaub");
    expect(await stop({ from: LATER, to: MON })).toContain("Ende liegt vor");
    expect(await stop(day(LATER, { portion: "stunden", minutes: 60 }))).toContain("Einzelne Stunden");
    expect(await stop({ kind: "ueberstunden", ...day(LATER) })).toContain("Stundenkonto");
    // Vormittag und Nachmittag desselben Tages gehen getrennt, zweimal derselbe nicht
    await ask("lena", day(LATER, { portion: "vormittag" }));
    expect(await stop(day(LATER, { portion: "vormittag" }))).toContain("Überschneidet");
    expect((await ask("lena", day(LATER, { portion: "nachmittag" }))).days).toBe(0.5);
    await ok("chef", "PUT", `/leave/accounts/${ids.lena}`, master({ exitDate: `${Y}-06-30` }));
    expect(await stop(day(addDays(LATER, 7)))).toContain("Austritt");
    expect((await call("lena", "POST", "/leave", { kind: "urlaub", from: LATER, to: LATER, userId: ids.tim })).statusCode).toBe(403);
  });

  it("baut Überstunden mit einem Antrag ab, einer genügt zum Genehmigen", async () => {
    await ok("chef", "PUT", `/overtime/accounts/${ids.lena}/start`, { minutes: 1200 });
    const two = await ask("lena", { kind: "ueberstunden", from: MON, to: addDays(MON, 1), lastHalf: true });
    expect(two).toMatchObject({ days: 1.5, overtimeMinutes: 720 });
    // Offene Anträge sind schon verplant: 1200 − 720 = 480
    expect((await call("lena", "POST", "/leave", { kind: "ueberstunden", from: LATER, to: addDays(LATER, 1) })).json().error).toContain("8 Std.");
    const hours = await ask("lena", { kind: "ueberstunden", from: LATER, to: LATER, portion: "stunden", minutes: 150 });
    expect((await ok("wim", "GET", "/leave/requests")).open).toHaveLength(2);
    expect((await decide("wim", two, "genehmigt")).statusCode).toBe(200);
    expect((await decide("bea", hours, "genehmigt")).statusCode).toBe(200);
    expect(await account("lena")).toMatchObject({ rest: 30, planned: 0, hours: { balance: 330, open: 0 } });

    // Die Freizeit steht auf dem Stundenkonto und lässt sich nur unter „Urlaub“ ändern
    const entries = (await ok("lena", "GET", "/overtime")).entries.filter((e: { kind: string }) => e.kind === "freizeit");
    expect(entries.map((e: { minutes: number }) => e.minutes).sort()).toEqual([150, 240, 480]);
    expect((await call("bea", "DELETE", `/overtime/bookings/${entries[0].id}`)).statusCode).toBe(409);
    expect((await call("chef", "POST", `/overtime/${entries[0].id}/decision`, { status: "abgelehnt", reason: "x", version: 1 })).statusCode).toBe(409);

    // Eigene Anträge entscheidet jemand anderes, nur der Chef darf selbst
    await ok("chef", "PUT", `/overtime/accounts/${ids.wim}/start`, { minutes: 480 });
    const own = await ask("wim", { kind: "ueberstunden", from: MON, to: MON });
    expect((await decide("wim", own, "genehmigt")).statusCode).toBe(403);
    expect((await ok("wim", "GET", "/leave/pending")).count).toBe(0);
    const chef = await ask("chef", { from: LATER, to: LATER });
    expect((await decide("chef", chef, "genehmigt")).statusCode).toBe(200);
  });

  it("storniert genehmigte Tage erst nach Bestätigung und gibt Stunden zurück", async () => {
    await ok("chef", "PUT", `/overtime/accounts/${ids.lena}/start`, { minutes: 480 });
    let r = await ask("lena", { kind: "ueberstunden", from: MON, to: MON });
    r = (await decide("bea", r, "genehmigt")).json();
    r = await ok("lena", "POST", `/leave/requests/${r.id}/cancel`);
    expect(r).toMatchObject({ status: "genehmigt", cancelRequested: true });
    expect((await account("lena")).hours.balance).toBe(0);
    expect((await ok("wim", "GET", `/leave/requests/${r.id}`)).hours).toEqual({ before: 0, after: 480 });
    r = (await decide("wim", r, "abgelehnt", "Wir brauchen dich dann nicht")).json();
    expect(r).toMatchObject({ status: "genehmigt", cancelRequested: false, rejectReason: "Wir brauchen dich dann nicht" });
    r = await ok("lena", "POST", `/leave/requests/${r.id}/cancel`);
    expect((await decide("wim", r, "storniert")).json()).toMatchObject({ status: "storniert", overtimeMinutes: 480 });
    expect((await account("lena")).hours.balance).toBe(480);
    await settle();
    expect((await ok("lena", "GET", "/news")).items[0].title).toBe("Antrag storniert");

    // offen: selbst zurückziehen; genehmigt: der Chef storniert mit Grund
    const open = await ask("lena", { from: LATER, to: LATER });
    expect((await call("tim", "POST", `/leave/requests/${open.id}/withdraw`)).statusCode).toBe(404);
    expect((await ok("lena", "POST", `/leave/requests/${open.id}/withdraw`)).status).toBe("storniert");
    const next = (await decide("chef", await ask("lena", { from: LATER, to: LATER }), "genehmigt")).json();
    expect((await decide("chef", next, "storniert")).statusCode).toBe(400);
    expect((await decide("chef", next, "storniert", "Krank")).json().status).toBe("storniert");
    expect(await account("lena")).toMatchObject({ rest: 30 });
  });

  it("lässt den Stellvertreter nur mit eingeschaltetem Recht Urlaub entscheiden", async () => {
    const r = await ask("lena", { from: MON, to: MON });
    expect((await call("wim", "PATCH", `/users/${ids.tim}`, { canApproveLeave: true })).statusCode).toBe(403);
    await ok("chef", "PATCH", `/users/${ids.wim}`, { canApproveLeave: true });
    expect((await ok("wim", "GET", "/leave/pending"))).toMatchObject({ count: 1, canApprove: true, canManage: false, canEditRules: false });
    expect((await decide("wim", r, "genehmigt")).statusCode).toBe(200);
    // Mit der Rolle endet auch die Vertretung
    expect(await ok("chef", "PATCH", `/users/${ids.wim}`, { role: "mitarbeiter" })).toMatchObject({ canApproveLeave: false, canApproveOvertime: false });
  });

  it("führt Konten mit Verlauf", async () => {
    expect((await call("lena", "GET", "/leave/accounts")).statusCode).toBe(403);
    expect((await call("wim", "GET", "/leave/accounts")).statusCode).toBe(403);
    expect((await ok("bea", "GET", `/leave/accounts?year=${Y}`)).map((a: { userName: string; rest: number }) => [a.userName, a.rest]))
      .toContainEqual(["LENA", 30]);
    const put = (body: object) => call("bea", "PUT", `/leave/accounts/${ids.lena}`, master(body));
    expect((await put({ correction: 1 })).json().error).toContain("Grund");
    expect((await put({ claim: 28.3 })).statusCode).toBe(400);
    const d = (await put({ claim: 24, correction: -0.5, reason: "Doppelt gezählt", days: [1, 2, 3, 4], daysFrom: `${Y}-06-01`, entryDate: `${Y - 3}-05-01` })).json();
    expect(d.account).toMatchObject({ claim: 24, corrections: -0.5, rest: 25.5 });
    expect(d.log.slice(0, 4).map((l: { text: string; actorName: string }) => `${l.actorName}: ${l.text}`)).toEqual([
      `BEA: Korrektur ${Y}: −0,5 Tage, Doppelt gezählt`, `BEA: Eintritt: 01.05.${Y - 3}`, `BEA: Arbeitstage ab 01.06.${Y}: Mo, Di, Mi, Do`, `BEA: Anspruch ${Y}: 28 → 24`]);
    expect((await call("bea", "PUT", `/leave/accounts/${ids.bea}`, master({ claim: 40 }))).statusCode).toBe(403);
    // Eine neue Woche ohne Freitag kostet weniger Tage, früherer Urlaub bleibt gleich
    expect((await ask("lena", { from: MON, to: addDays(MON, 4) })).days).toBe(5);
    expect((await ask("lena", { from: LATER, to: addDays(LATER, 4) })).days).toBe(4);
    // Ohne Anspruch geht kein Urlaub
    await ok("chef", "POST", "/users", { username: "neu", displayName: "Neu", role: "mitarbeiter", password: "neu-passwort" });
    expect((await call("bea", "POST", "/leave", { kind: "urlaub", from: MON, to: MON, userId: await idOf("neu") })).json().error).toContain("kein Urlaubsanspruch");
  });
  const idOf = async (u: string) => (await db.query("SELECT id FROM users WHERE username = $1", [u])).rows[0].id as string;

  it("trägt vergangene Tage für andere sofort ein, künftige und eigene gehen den normalen Weg", async () => {
    let past = addDays(berlinDay(new Date()), -20);
    while (countDays({ workdays: [] } as unknown as LeavePerson, [], period(past)).total === 0) past = addDays(past, -1);
    const year = Number(past.slice(0, 4));
    for (const u of ["lena", "bea"]) await ok("chef", "PUT", `/leave/accounts/${ids[u]}`, master({ year, carry: 0 }));
    const r = await ok("bea", "POST", "/leave", { kind: "urlaub", from: past, to: past, userId: ids.lena });
    expect(r).toMatchObject({ status: "genehmigt", userName: "LENA" });
    expect((await ok("lena", "GET", `/leave?year=${year}`)).account).toMatchObject({ taken: 1, rest: 27 });
    await settle();
    expect(events.size).toBe(0);
    expect((await ok("bea", "POST", "/leave", { kind: "urlaub", from: past, to: past })).status).toBe("offen");
    expect((await ok("bea", "POST", "/leave", { kind: "urlaub", from: MON, to: MON, userId: ids.lena })).status).toBe("offen");
  });

  it("zieht Betriebsferien bei allen ab und zeigt Abwesende ohne Grund", async () => {
    expect((await call("wim", "POST", "/leave/blocks", { kind: "ferien", name: "x", from: LATER, to: LATER })).statusCode).toBe(403);
    const rules = await ok("chef", "POST", "/leave/blocks", { kind: "ferien", name: "Sommer", from: LATER, to: addDays(LATER, 4) });
    expect(await account("tim")).toMatchObject({ closureDays: 5, planned: 5, rest: 25 });
    expect(await ok("tim", "POST", "/leave/check", { kind: "urlaub", from: addDays(LATER, 4), to: addDays(LATER, 7) })).toMatchObject({ days: 1, closureDays: 1 });

    await decide("chef", await ask("lena", { kind: "sonderurlaub", from: MON, to: MON }), "genehmigt");
    await ask("wim", { from: MON, to: MON });
    const view = async (u: string) => (await ok(u, "GET", `/leave/calendar?from=${Y}-01-01&to=${Y}-12-31`)).absences
      .map((a: { userName: string; kind: string | null; status: string }) => [a.userName, a.kind, a.status]);
    expect(await view("tim")).toEqual([["LENA", null, "genehmigt"]]);
    expect(await view("chef")).toEqual([["LENA", "sonderurlaub", "genehmigt"], ["WIM", "urlaub", "offen"]]);
    expect((await ok("tim", "POST", "/leave/check", { kind: "urlaub", from: MON, to: MON })).warnings).toEqual(["LENA ist in dieser Zeit auch nicht da."]);
    expect((await ok("tim", "GET", `/leave/calendar?from=${Y}-01-01&to=${Y}-12-31`)).holidays).toHaveLength(11);

    const after = await ok("chef", "DELETE", `/leave/blocks/${rules.blocks[0].id}`);
    expect(after.log[0].text).toContain("Betriebsferien „Sommer“");
    expect(await account("tim")).toMatchObject({ closureDays: 0, rest: 30 });
  });

  it("schreibt genehmigte Tage in den Kalender, ohne sie allen zu melden", async () => {
    await db.query("UPDATE users SET hiw_kategorie = 7, hiw_kategorie_name = 'Lena', hiw_kategorie_farbe = '#112233' WHERE id = $1", [ids.lena]);
    await checkCalendar(db, cal);
    await cal.create({ title: "Montage", start: `${MON}T08:00:00Z`, end: `${MON}T10:00:00Z`, hiwKategorie: { nr: 7, name: "Lena", color: null } }, { id: ids.chef!, name: "chef" });
    const r = await ask("lena", { from: MON, to: addDays(MON, 1) });
    expect((await ok("chef", "GET", `/leave/requests/${r.id}`)).events).toMatchObject([{ title: "[Lena] Montage" }]);
    events.clear();
    const done = (await decide("chef", r, "genehmigt")).json();
    await settle();
    const id = [...events.keys()][0]!;
    expect(events.get(id)).toMatchObject({ title: "[Lena] Urlaub", start: MON, end: addDays(MON, 2), allDay: true });
    expect(await checkCalendar(db, cal)).toEqual([]);
    // Dort lässt er sich nicht ändern, und gelöscht kommt er wieder
    expect((await call("chef", "DELETE", `/calendar/events/${id}`)).statusCode).toBe(409);
    expect((await call("lena", "PATCH", `/calendar/events/${id}`, { title: "Party" })).statusCode).toBe(409);
    expect((await ok("chef", "GET", `/calendar/events?from=${MON}&to=${addDays(MON, 3)}`))[0].editable).toBe(false);
    events.clear();
    await leaveCalendar.checkAll();
    expect([...events.values()].map((e) => e.title)).toEqual(["[Lena] Urlaub"]);
    const again = [...events.values()][0]!;
    events.set(again.id, { ...again, start: addDays(MON, 7), end: addDays(MON, 8) });
    await leaveCalendar.checkAll();
    expect(events.get(again.id)).toMatchObject({ start: MON, end: addDays(MON, 2) });

    await decide("chef", done, "storniert", "Doch nicht");
    await settle();
    expect(events.size).toBe(0);

    // Google fällt aus: Die Entscheidung gilt trotzdem, der Termin kommt später
    offline = true;
    expect((await decide("chef", await ask("tim", { kind: "unbezahlt", from: LATER, to: LATER }), "genehmigt")).statusCode).toBe(200);
    await settle();
    offline = false;
    await leaveCalendar.checkAll();
    expect([...events.values()].map((e) => e.title)).toEqual(["TIM: abwesend"]);
  });

  it("erinnert im Herbst einmal an Resturlaub und hält das fest", async () => {
    await ask("lena", { from: MON, to: MON });
    expect(await dueReminders(db, `${Y}-09-30`)).toEqual([]);
    const due = await dueReminders(db, `${Y}-10-01`);
    expect(due.find((d) => d.userId === ids.lena)).toMatchObject({ year: Y, days: 29, text: expect.stringContaining("29 Tage Urlaub") });
    expect(await dueReminders(db, `${Y}-10-02`)).toEqual([]);
    news.leaveReminder(due);
    await settle();
    expect((await ok("tim", "GET", "/news")).items).toMatchObject([{ kind: "urlaub", title: "Resturlaub" }]);
    expect((await ok("chef", "GET", `/leave/accounts/${ids.lena}`)).log[0]).toMatchObject({ actorName: "App", text: expect.stringContaining("Hinweis verschickt") });
  });
});
