import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import ExcelJS from "exceljs";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");
const tokens: Record<string, string> = {};
const ids: Record<string, string> = {};
let app: ReturnType<typeof buildApp>;
let root: string;

const call = (user: string, method: string, p: string, payload?: unknown) =>
  app.inject({ method: method as "GET", url: `/api${p}`, headers: { authorization: `Bearer ${tokens[user]}` }, payload: payload as object });

const login = async (username: string) =>
  (await app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password: `${username}-passwort` } })).json();

describe.skipIf(!url)("Überstunden", () => {
  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    app = buildApp({ db, storage: new Storage(root), config: { PROJECT_FOLDERS: [], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example" } });
    await ensureAdmin(db, "chef", "chef-passwort");
    tokens.chef = (await login("chef")).token;
    for (const u of ["max", "eva", "pl"]) {
      const role = u === "pl" ? "projektleiter" : "mitarbeiter";
      await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role, password: `${u}-passwort` });
      const s = await login(u);
      tokens[u] = s.token;
      ids[u] = s.user.id;
    }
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
  const allowEva = () => call("chef", "PATCH", `/users/${ids.eva}`, { canApproveOvertime: true });

  it("verlangt nur Datum und Dauer, Kunde ist freiwillig", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 150 });
    expect(e).toMatchObject({ date: "2026-12-18", minutes: 150, customerName: null, status: "offen", userName: "MAX" });
    const k = await add("max", { date: "2026-12-19", minutes: 30, customerName: " Familie Beispiel ", hiwKundnr: 10234, note: "Montage" });
    expect(k).toMatchObject({ customerName: "Familie Beispiel", hiwKundnr: 10234, note: "Montage" });
    for (const bad of [{ minutes: 60 }, { date: "2026-12-18" }, { date: "2026-02-30", minutes: 60 },
      { date: "2026-12-18", minutes: 0 }, { date: "2026-12-18", minutes: 1441 }, { date: "2999-01-01", minutes: 60 }]) {
      expect((await call("max", "POST", "/overtime", bad)).statusCode).toBe(400);
    }
    expect((await call("max", "GET", "/overtime")).json().map((x: { date: string }) => x.date)).toEqual(["2026-12-19", "2026-12-18"]);
    expect((await call("eva", "GET", "/overtime")).json()).toEqual([]);
  });

  it("lässt nur bestimmte Mitarbeiter und Admins freigeben", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 60 });
    const ok = { status: "freigegeben", version: e.version };
    for (const u of ["max", "eva", "pl"]) {
      expect((await call(u, "POST", `/overtime/${e.id}/decision`, ok)).statusCode).toBe(403);
      expect((await call(u, "GET", "/overtime/all")).statusCode).toBe(403);
      expect((await call(u, "GET", "/overtime/export")).statusCode).toBe(403);
      expect((await call(u, "GET", "/overtime/pending")).json()).toEqual({ canApprove: false, count: 0 });
    }
    // Das Recht vergibt nur der Admin
    expect((await call("eva", "PATCH", `/users/${ids.eva}`, { canApproveOvertime: true })).statusCode).toBe(403);
    expect((await allowEva()).json().canApproveOvertime).toBe(true);
    expect((await call("eva", "GET", "/overtime/pending")).json()).toEqual({ canApprove: true, count: 1 });
    const done = await call("eva", "POST", `/overtime/${e.id}/decision`, ok);
    expect(done.json()).toMatchObject({ status: "freigegeben", decidedByName: "EVA" });

    // Eigene Stunden gibt nur ein Admin selbst frei
    const own = await add("eva", { date: "2026-12-18", minutes: 60 });
    expect((await call("eva", "GET", "/overtime/pending")).json().count).toBe(0);
    expect((await call("eva", "POST", `/overtime/${own.id}/decision`, { status: "freigegeben", version: own.version })).statusCode).toBe(403);
    const chef = await add("chef", { date: "2026-12-18", minutes: 60 });
    expect((await call("chef", "POST", `/overtime/${chef.id}/decision`, { status: "freigegeben", version: chef.version })).statusCode).toBe(200);
  });

  it("sperrt freigegebene Einträge und öffnet abgelehnte nach einer Änderung wieder", async () => {
    const e = await add("max", { date: "2026-12-18", minutes: 60 });
    expect((await call("chef", "POST", `/overtime/${e.id}/decision`, { status: "abgelehnt", version: e.version })).statusCode).toBe(400);
    const no = (await call("chef", "POST", `/overtime/${e.id}/decision`, { status: "abgelehnt", reason: "Kunde fehlt", version: e.version })).json();
    expect(no).toMatchObject({ status: "abgelehnt", rejectReason: "Kunde fehlt" });
    expect((await call("eva", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 1 })).statusCode).toBe(404);
    const changed = (await call("max", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 90, customerName: "Haus K" })).json();
    expect(changed).toMatchObject({ status: "offen", minutes: 90, rejectReason: null, decidedByName: null });
    // Veralteter Stand wird nicht freigegeben
    expect((await call("chef", "POST", `/overtime/${e.id}/decision`, { status: "freigegeben", version: no.version })).statusCode).toBe(409);
    expect((await call("chef", "POST", `/overtime/${e.id}/decision`, { status: "freigegeben", version: changed.version })).statusCode).toBe(200);
    expect((await call("max", "PUT", `/overtime/${e.id}`, { date: "2026-12-18", minutes: 500 })).statusCode).toBe(409);
    expect((await call("max", "DELETE", `/overtime/${e.id}`)).statusCode).toBe(409);
    const other = await add("max", { date: "2026-12-17", minutes: 15 });
    expect((await call("max", "DELETE", `/overtime/${other.id}`)).statusCode).toBe(200);
  });

  it("liefert Übersicht und Excel-Tabelle für einen Zeitraum", async () => {
    const a = await add("max", { date: "2026-11-10", minutes: 90, customerName: "=1+1", note: "Alt" });
    await add("max", { date: "2026-11-30", minutes: 45 });
    await add("eva", { date: "2026-12-01", minutes: 60 });
    await call("chef", "POST", `/overtime/${a.id}/decision`, { status: "freigegeben", version: a.version });
    // Offene Einträge erscheinen immer, entschiedene nur im Zeitraum
    expect((await call("chef", "GET", "/overtime/all?from=2026-12-01&to=2026-12-31")).json()).toHaveLength(2);
    expect((await call("chef", "GET", "/overtime/all?from=2026-11-01&to=2026-11-30")).json()).toHaveLength(3);

    const res = await call("chef", "GET", "/overtime/export?from=2026-11-01&to=2026-11-30");
    expect(res.statusCode).toBe(200);
    const wb = new ExcelJS.Workbook();
    await wb.xlsx.load(res.rawPayload as unknown as ArrayBuffer);
    const list = wb.getWorksheet("Überstunden")!;
    expect(list.rowCount).toBe(3);
    expect((list.getCell("A2").value as Date).toISOString().slice(0, 10)).toBe("2026-11-10");
    expect(list.getCell("C2").value).toBe(1.5);
    expect(list.getCell("D2").value).toBe("=1+1");
    expect(list.getCell("G2").value).toBe("Freigegeben");
    const sums = wb.getWorksheet("Summe je Mitarbeiter")!;
    expect([sums.getCell("A2").value, sums.getCell("B2").value, sums.getCell("C2").value]).toEqual(["MAX", 1.5, 0.75]);
  });
});
