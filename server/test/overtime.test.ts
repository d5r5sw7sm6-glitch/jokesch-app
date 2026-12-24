import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import ExcelJS from "exceljs";
import { afterAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { createDb } from "../src/db.js";
import type { Mail } from "../src/mail.js";
import { migrate } from "../src/migrate.js";
import { berlinDay, durationText } from "../src/overtime.js";
import { Storage } from "../src/storage.js";

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");
const tokens: Record<string, string> = {};
const ids: Record<string, string> = {};
let app: ReturnType<typeof buildApp>;
let root: string;
let mails: Mail[];
let mailError: Error | null;
let mailFailures: number;

const call = (user: string, method: string, p: string, payload?: unknown) =>
  app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });

const login = async (username: string) =>
  (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password: `${username}-passwort` } })).json();

it("schreibt Dauern aus", () => {
  expect([0, 45, 60, 150, -90].map(durationText)).toEqual(["0 Min.", "45 Min.", "1 Std.", "2 Std. 30 Min.", "−1 Std. 30 Min."]);
});

describe.skipIf(!url)("Überstunden und Freizeit", () => {
  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    mails = [];
    mailError = null;
    mailFailures = 0;
    app = buildApp({
      db, storage: new Storage(root), config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example" },
      mailer: { send: async (m) => { if (mailError) { mailFailures++; throw mailError; } mails.push(m); } },
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    tokens.chef = (await login("chef")).token;
    // eva = Werkstatt (sehen, freigeben), bea = Buchhaltung (sehen, buchen)
    for (const u of ["max", "eva", "bea", "pl"]) {
      const role = u === "pl" ? "projektleiter" : "mitarbeiter";
      await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role, password: `${u}-passwort` });
      const s = await login(u);
      tokens[u] = s.token;
      ids[u] = s.user.id;
    }
    await call("chef", "PATCH", `/users/${ids.eva}`, { canViewOvertime: true, canApproveOvertime: true, notifyOvertime: true, email: "werkstatt@example.com" });
    await call("chef", "PATCH", `/users/${ids.bea}`, { canViewOvertime: true, canBookTimeOff: true });
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  const add = async (user: string, body: object) => {
    const r = await call(user, "POST", "/overtime", body);
    expect(r.statusCode).toBe(201);
    return r.json();
  };
  const approve = (user: string, e: { id: string; version: number }) =>
    call(user, "POST", `/overtime/${e.id}/decision`, { status: "freigegeben", version: e.version });
  const start = (user: string, minutes: number) => call("bea", "PUT", `/overtime/accounts/${ids[user]}/start`, { minutes });
  const balance = async (user: string) => (await call(user, "GET", "/overtime")).json().account.balance as number;

  it("verlangt nur Datum und Dauer, Kunde ist freiwillig", async () => {
    expect(await add("max", { date: "2026-12-18", minutes: 150 }))
      .toMatchObject({ kind: "ueberstunden", date: "2026-12-18", minutes: 150, customerName: null, status: "offen", userName: "MAX" });
    expect(await add("max", { date: "2026-12-19", minutes: 30, customerName: " Familie Beispiel ", hiwKundnr: 10234, note: "Montage" }))
      .toMatchObject({ customerName: "Familie Beispiel", hiwKundnr: 10234, note: "Montage" });
    for (const bad of [{ minutes: 60 }, { date: "2026-12-18" }, { date: "2026-02-30", minutes: 60 }, { date: "2026-12-18", minutes: 0 },
      { date: "2026-12-18", minutes: 1441 }, { date: "2999-01-01", minutes: 60 }, { kind: "anfangsstand", date: "2026-12-18", minutes: 60 }]) {
      expect((await call("max", "POST", "/overtime", bad)).statusCode).toBe(400);
    }
    const mine = (await call("max", "GET", "/overtime")).json();
    expect(mine.entries.map((x: { date: string }) => x.date)).toEqual(["2026-12-19", "2026-12-18"]);
    expect(mine.account).toMatchObject({ balance: 0, openOvertime: 180 });
    expect((await call("eva", "GET", "/overtime")).json().entries).toEqual([]);
  });

  it("erkennt das eigene Konto auch in anderer Schreibweise der Kennung", async () => {
    const forms = [ids.bea!, ids.bea!.toUpperCase(), `{${ids.bea}}`, ids.bea!.replaceAll("-", "")];
    for (const id of forms) {
      expect([id, (await call("bea", "PUT", `/overtime/accounts/${encodeURIComponent(id)}/start`, { minutes: 600 })).statusCode]).toEqual([id, 403]);
    }
    await call("chef", "PUT", `/overtime/accounts/${ids.bea}/start`, { minutes: 600 });
    for (const id of forms.slice(0, 2)) {
      expect((await call("bea", "POST", "/overtime/bookings", { userId: id, date: "2026-12-18", minutes: 60 })).statusCode).toBe(403);
    }
    expect(await balance("bea")).toBe(600);
  });

  it("trennt die Rechte Übersicht, Freigabe und Buchen", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 60 });
    const book = { userId: ids.max, date: "2026-12-18", minutes: 10 };
    const status = async (u: string) => [
      (await call(u, "GET", "/overtime/accounts")).statusCode,
      (await call(u, "GET", `/overtime/accounts/${ids.max}`)).statusCode,
      (await call(u, "GET", "/overtime/export")).statusCode,
      (await call(u, "GET", "/overtime/requests")).statusCode,
      (await call(u, "POST", `/overtime/${e.id}/decision`, { status: "freigegeben", version: 99 })).statusCode,
      (await call(u, "POST", "/overtime/bookings", book)).statusCode,
      (await call(u, "PUT", `/overtime/accounts/${ids.max}/start`, { minutes: 0 })).statusCode,
    ];
    // 409 = berechtigt, aber veralteter Stand bzw. zu wenig auf dem Konto
    expect(await status("max")).toEqual([403, 403, 403, 403, 403, 403, 403]);
    expect(await status("pl")).toEqual([403, 403, 403, 403, 403, 403, 403]);
    expect(await status("eva")).toEqual([200, 200, 200, 200, 409, 403, 403]);
    expect(await status("bea")).toEqual([200, 200, 200, 403, 403, 409, 200]);
    expect(await status("chef")).toEqual([200, 200, 200, 200, 409, 409, 200]);
    expect((await call("eva", "PATCH", `/users/${ids.eva}`, { canBookTimeOff: true })).statusCode).toBe(403);
    expect((await call("eva", "GET", "/overtime/pending")).json()).toEqual({ canView: true, canApprove: true, canBook: false, count: 1 });
    expect((await call("max", "GET", "/overtime/pending")).json()).toEqual({ canView: false, canApprove: false, canBook: false, count: 0 });
    expect((await approve("eva", e)).json()).toMatchObject({ status: "freigegeben", decidedByName: "EVA" });

    // Eigene Einträge gibt nur ein Admin selbst frei
    const own = await add("eva", { date: "2026-12-18", minutes: 60 });
    expect((await call("eva", "GET", "/overtime/pending")).json().count).toBe(0);
    expect((await approve("eva", own)).statusCode).toBe(403);
    expect((await approve("chef", await add("chef", { date: "2026-12-18", minutes: 60 }))).statusCode).toBe(200);
  });

  it("führt das Stundenkonto und lässt nur vorhandene Stunden als Freizeit zu", async () => {
    expect((await start("max", 600)).json().balance).toBe(600);
    const plus = await add("max", { date: "2026-12-18", minutes: 90 });
    expect(await balance("max")).toBe(600);
    await approve("eva", plus);
    expect(await balance("max")).toBe(690);

    expect((await call("max", "POST", "/overtime", { kind: "freizeit", date: "2027-01-05", minutes: 691 })).statusCode).toBe(409);
    const a = await add("max", { kind: "freizeit", date: "2027-01-05", minutes: 480, customerName: "egal", note: "Ab Mittag frei" });
    expect(a.customerName).toBeNull();
    const b = await add("max", { kind: "freizeit", date: "2027-01-06", minutes: 480 });
    expect(await balance("max")).toBe(690);
    // Beide zusammen übersteigen das Konto: auch bei gleichzeitiger Freigabe geht nur eine durch
    const codes = (await Promise.all([approve("eva", a), approve("chef", b)])).map((r) => r.statusCode).sort();
    expect(codes).toEqual([200, 409]);
    expect(await balance("max")).toBe(210);

    // Buchhaltung bucht direkt und kann zurücknehmen; der Mitarbeiter kann die Buchung nicht löschen
    const booking = (await call("bea", "POST", "/overtime/bookings", { userId: ids.max, date: "2026-12-23", minutes: 200 })).json();
    expect(booking).toMatchObject({ kind: "freizeit", status: "freigegeben", createdByName: "BEA" });
    expect(await balance("max")).toBe(10);
    expect((await call("max", "DELETE", `/overtime/${booking.id}`)).statusCode).toBe(409);
    expect((await call("bea", "DELETE", `/overtime/bookings/${plus.id}`)).statusCode).toBe(409);
    expect((await call("bea", "DELETE", `/overtime/bookings/${booking.id}`)).statusCode).toBe(200);
    expect(await balance("max")).toBe(210);
    // Anfangsstand lässt sich korrigieren, bleibt aber einer; den eigenen setzt nur der Admin
    expect((await start("max", 660)).json().balance).toBe(270);
    expect((await start("bea", 600)).statusCode).toBe(403);
    const list = (await call("bea", "GET", "/overtime/accounts")).json();
    expect(list[0]).toMatchObject({ userName: "MAX", balance: 270 });
    expect(list).toHaveLength(5);
  });

  it("sperrt freigegebene Einträge und öffnet abgelehnte nach einer Änderung wieder", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 60 });
    const reject = (reason?: string) => call("eva", "POST", `/overtime/${e.id}/decision`, { status: "abgelehnt", reason, version: e.version });
    expect((await reject()).statusCode).toBe(400);
    const no = (await reject("Kunde fehlt")).json();
    expect(no).toMatchObject({ status: "abgelehnt", rejectReason: "Kunde fehlt" });
    expect((await call("eva", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 1 })).statusCode).toBe(404);
    const changed = (await call("max", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 90, customerName: "Haus K" })).json();
    expect(changed).toMatchObject({ status: "offen", minutes: 90, rejectReason: null, decidedByName: null });
    expect((await approve("eva", no)).statusCode).toBe(409); // veralteter Stand
    expect((await approve("eva", changed)).statusCode).toBe(200);
    expect((await call("max", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 500 })).statusCode).toBe(409);
    expect((await call("max", "DELETE", `/overtime/${e.id}`)).statusCode).toBe(409);
    const other = await add("max", { date: "2026-12-17", minutes: 15 });
    expect((await call("max", "DELETE", `/overtime/${other.id}`)).statusCode).toBe(200);
    expect((await call("eva", "GET", "/overtime/requests")).json()).toMatchObject({ open: [], decided: [{ id: e.id }] });
  });

  it("liefert die Excel-Tabelle mit drei Blättern", async () => {
    await start("max", 600);
    await approve("eva", await add("max", { date: "2026-11-10", minutes: 90, customerName: "=1+1" }));
    await approve("eva", await add("max", { kind: "freizeit", date: "2026-11-20", minutes: 240 }));
    await add("eva", { date: "2026-12-01", minutes: 60 });
    const res = await call("bea", "GET", "/overtime/export?from=2026-11-01&to=2026-11-30");
    const wb = new ExcelJS.Workbook();
    await wb.xlsx.load(res.rawPayload as unknown as ArrayBuffer);
    const cells = (name: string, row: number, cols: string) => [...cols].map((c) => wb.getWorksheet(name)!.getCell(`${c}${row}`).value);
    expect(wb.worksheets.map((w) => [w.name, w.rowCount])).toEqual([["Überstunden", 2], ["Freizeit", 2], ["Stand je Mitarbeiter", 6]]);
    expect((cells("Überstunden", 2, "A")[0] as Date).toISOString().slice(0, 10)).toBe("2026-11-10");
    expect(cells("Überstunden", 2, "BCDG")).toEqual(["MAX", 1.5, "=1+1", "Freigegeben"]);
    expect(cells("Freizeit", 2, "BCE")).toEqual(["MAX", 4, "MAX"]);
    expect(cells("Stand je Mitarbeiter", 5, "ABCDE")).toEqual(["MAX", 10, 1.5, 4, 7.5]);
  });

  it("schickt bei Anträgen eine E-Mail mit Link, auch ein Fehler hält den Eintrag nicht auf", async () => {
    await start("max", 600);
    const e = await add("max", { kind: "freizeit", date: "2027-01-05", minutes: 240, note: "<b>frei</b>" });
    await vi.waitFor(() => expect(mails).toHaveLength(1));
    expect(mails[0]).toMatchObject({ to: "werkstatt@example.com", subject: "Freizeit: MAX, 4 Std. am 05.01.2027" });
    expect(mails[0]!.html).toContain(`https://app.example/freigabe/${e.id}`);
    expect(mails[0]!.html).toContain("&lt;b&gt;frei");
    expect(mails[0]!.text).toContain("Aktueller Stand: 10 Std.");
    // Eigene Anträge gehen nicht an einen selbst
    await add("eva", { date: "2026-12-18", minutes: 60 });
    mailError = new Error("Postfach weg");
    await add("max", { date: "2026-12-18", minutes: 60 });
    // Der Versand läuft im Hintergrund: erst weiter, wenn er wirklich gescheitert ist
    await vi.waitFor(() => expect(mailFailures).toBe(1));
    const test = await call("chef", "POST", "/overtime/mail-test", { userId: ids.eva });
    expect([test.statusCode, test.json().error]).toEqual([502, "Die E-Mail wurde nicht angenommen: Postfach weg"]);
    mailError = null;
    expect((await call("chef", "POST", "/overtime/mail-test", { userId: ids.max })).statusCode).toBe(400);
    expect((await call("eva", "POST", "/overtime/mail-test", { userId: ids.eva })).statusCode).toBe(403);
    expect((await call("chef", "POST", "/overtime/mail-test", { userId: ids.eva })).statusCode).toBe(200);
    expect(mails.map((m) => m.subject)).toEqual(["Freizeit: MAX, 4 Std. am 05.01.2027", "Test der Jokesch-App"]);
  });

  it("gibt im Browser erst nach Anmeldung und Klick frei", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 60, note: "<script>x</script>" });
    const page = (method: "GET" | "POST", p: string, cookie = "", form?: Record<string, string>) => app.inject({
      method, url: p, headers: { cookie, ...(form ? { "content-type": "application/x-www-form-urlencoded" } : {}) },
      payload: form ? new URLSearchParams(form).toString() : undefined,
    });
    const signIn = async (u: string, password = `${u}-passwort`) => page("POST", "/freigabe/anmelden", "", { username: u, password, next: e.id });
    const link = `/freigabe/${e.id}`;
    const ok = { status: "freigegeben", version: String(e.version) };

    expect((await page("GET", link)).body).toContain("Anmelden");
    expect((await page("POST", link, "", ok)).body).toContain("Anmelden");
    expect((await signIn("eva", "falsch")).statusCode).toBe(401);
    const max = (await signIn("max")).headers["set-cookie"] as string;
    expect((await page("POST", link, max.split(";")[0], ok)).statusCode).toBe(403);
    expect((await call("max", "GET", "/overtime")).json().entries[0].status).toBe("offen");

    const r = await signIn("eva");
    expect([r.statusCode, r.headers.location]).toEqual([303, link]);
    expect(r.headers["set-cookie"]).toMatch(/HttpOnly; SameSite=Lax; .*; Secure/);
    const eva = (r.headers["set-cookie"] as string).split(";")[0]!;
    const shown = (await page("GET", link, eva)).body;
    expect(shown).toContain("Überstunden von MAX");
    expect(shown).not.toContain("<script>");
    expect((await call("max", "GET", "/overtime")).json().entries[0].status).toBe("offen"); // Ansehen allein ändert nichts
    expect((await page("GET", "/freigabe", eva)).body).toContain(link);
    expect((await page("POST", link, eva, { status: "abgelehnt", version: "1", reason: "" })).statusCode).toBe(400);
    expect((await page("POST", link, eva, ok)).statusCode).toBe(303);
    expect((await page("GET", link, eva)).body).toContain("von EVA");
    expect(await balance("max")).toBe(60);
    expect((await page("GET", "/freigabe/unsinn", eva)).statusCode).toBe(404);
    // Fremde Weiterleitung wird ignoriert
    expect((await page("POST", "/freigabe/anmelden", "", { username: "eva", password: "eva-passwort", next: "//boese.example" })).headers.location).toBe("/freigabe");
    await page("POST", "/freigabe/abmelden", eva);
    expect((await page("GET", link, eva)).body).toContain("Benutzername");
  });

  it("nimmt den Kalendertag in Deutschland", () => {
    expect(berlinDay(new Date("2026-12-21T23:30:00Z"))).toBe("2026-12-22");
  });
});
