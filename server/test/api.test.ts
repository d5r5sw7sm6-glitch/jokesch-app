import { mkdir, mkdtemp, readdir, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { createDb } from "../src/db.js";
import { hashPassword } from "../src/password.js";
import { migrate } from "../src/migrate.js";
import { Storage } from "../src/storage.js";

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");
let app: ReturnType<typeof buildApp>;
let root: string;
const tokens: Record<string, string> = {};

const call = (user: string, method: string, path: string, payload?: unknown) =>
  app.inject({
    method: method as "GET",
    url: `/api${path}`,
    headers: { authorization: `Bearer ${tokens[user] ?? user}` },
    payload: payload as object,
  });

const login = (username: string, password: string) =>
  app.inject({ method: "POST", url: "/api/auth/login", payload: { username, password } });

describe.skipIf(!url)("API", () => {
  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    app = buildApp({
      db,
      storage: new Storage(root),
      config: { PROJECT_FOLDERS: ["Fotos", "Kunde"], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example" },
    });
    await ensureAdmin(db, "chef", "chef-passwort");
    tokens.chef = (await login("chef", "chef-passwort")).json().token;
    const roles: Record<string, string> = { pl: "projektleiter", max: "mitarbeiter", eva: "mitarbeiter" };
    for (const [u, role] of Object.entries(roles)) {
      const res = await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role, password: `${u}-passwort` });
      expect(res.statusCode).toBe(201);
      tokens[u] = (await login(u, `${u}-passwort`)).json().token;
    }
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  const userId = async (username: string) =>
    (await call("chef", "GET", "/users")).json().find((u: { username: string }) => u.username === username).id as string;

  it("meldet mit Benutzername und Passwort an und lehnt Falsches ab", async () => {
    expect((await app.inject({ method: "GET", url: "/api/me" })).statusCode).toBe(401);
    expect((await call("unbekannt", "GET", "/me")).statusCode).toBe(401);
    expect((await login("max", "falsch")).statusCode).toBe(401);
    expect((await login("MAX", "max-passwort")).statusCode).toBe(200);
    expect((await call("chef", "GET", "/me")).json().role).toBe("admin");
    expect((await call("pl", "GET", "/me")).json().role).toBe("projektleiter");
    // Abmelden beendet die Sitzung
    expect((await call("max", "POST", "/auth/logout")).statusCode).toBe(200);
    expect((await call("max", "GET", "/me")).statusCode).toBe(401);
  });

  it("meldet erst nach 90 Tagen ohne Nutzung ab", async () => {
    const id = await userId("max");
    const left = async () => Number((await db.query(
      "SELECT extract(epoch FROM expires_at - now()) / 86400 AS days FROM sessions WHERE user_id = $1", [id])).rows[0].days);
    const setLeft = (time: string) => db.query("UPDATE sessions SET expires_at = now() + $2::interval WHERE user_id = $1", [id, time]);
    // Kurz vor Ablauf benutzt: wieder volle 90 Tage
    await setLeft("1 hour");
    expect((await call("max", "GET", "/me")).statusCode).toBe(200);
    expect(await left()).toBeCloseTo(90, 1);
    // Heute schon verlängert: nicht bei jeder Anfrage schreiben
    await setLeft("89 days 12 hours");
    expect((await call("max", "GET", "/me")).statusCode).toBe(200);
    expect(await left()).toBeCloseTo(89.5, 1);
    // 90 Tage nicht benutzt: abgemeldet, und die Sitzung lebt nicht wieder auf
    await setLeft("-1 minute");
    expect((await call("max", "GET", "/me")).statusCode).toBe(401);
    expect((await call("max", "GET", "/me")).statusCode).toBe(401);
  });

  it("bremst wiederholte Fehlversuche", async () => {
    for (let i = 0; i < 10; i++) await login("eva", "falsch");
    expect((await login("eva", "eva-passwort")).statusCode).toBe(429);
  });

  const loginFrom = (ip: string, username: string, password: string) =>
    app.inject({ method: "POST", url: "/api/auth/login", headers: { "x-forwarded-for": ip }, payload: { username, password } });

  it("lässt auch viele gleichzeitige Anmeldeversuche nicht durch", async () => {
    const tries = await Promise.all(Array.from({ length: 60 }, (_, i) => login("eva", i === 40 ? "eva-passwort" : `falsch-${i}`)));
    expect(tries.filter((r) => r.statusCode === 401)).toHaveLength(10);
    expect(tries.filter((r) => r.statusCode === 429)).toHaveLength(50);
  });

  it("sperrt nur die Adresse mit den Fehlversuchen, nicht das Konto", async () => {
    for (let i = 0; i < 12; i++) await loginFrom("203.0.113.7", "chef", "falsch");
    expect((await loginFrom("203.0.113.7", "chef", "chef-passwort")).statusCode).toBe(429);
    expect((await loginFrom("198.51.100.4", "chef", "chef-passwort")).statusCode).toBe(200);
  });

  it("nimmt Adressen nur vom eigenen Proxy an", async () => {
    // Direkt aus dem Büronetz: der mitgeschickte Wert zählt nicht, also hilft Wechseln nicht
    const direct = (i: number, password: string) => app.inject({
      method: "POST", url: "/api/auth/login", remoteAddress: "192.168.1.50",
      headers: { "x-forwarded-for": `203.0.113.${i}` }, payload: { username: "eva", password },
    });
    for (let i = 0; i < 10; i++) await direct(i, "falsch");
    expect((await direct(99, "eva-passwort")).statusCode).toBe(429);
  });

  it("lehnt überlange Anmeldedaten ab, ohne sie sich zu merken", async () => {
    expect((await login("x".repeat(500), "falsch")).statusCode).toBe(401);
    expect((await login("eva", "x".repeat(20_000))).statusCode).toBe(413);
    const form = await app.inject({
      method: "POST", url: "/freigabe/anmelden", headers: { "content-type": "application/x-www-form-urlencoded" },
      payload: `username=${"x".repeat(20_000)}&password=y`,
    });
    expect(form.statusCode).toBe(413);
  });

  it("prüft die Anmeldung, bevor der Inhalt gelesen wird", async () => {
    const put = (token: string, type: string) => app.inject({
      method: "PUT", url: "/api/daten/files?path=x.txt",
      headers: { authorization: `Bearer ${token}`, "content-type": type }, payload: "{kein json",
    });
    expect((await put("falsch", "application/json")).statusCode).toBe(401);
    // Große Inhalte nur als Rohdaten, nie als JSON
    expect((await put(tokens.max, "application/json")).statusCode).toBe(415);
    expect((await put(tokens.max, "application/octet-stream")).statusCode).toBe(201);
  });

  it("übersteht viele gleichzeitige Chat-Nachrichten", async () => {
    const chat = (await call("max", "GET", "/chats")).json()[0].id;
    const sent = await Promise.all(Array.from({ length: 40 }, (_, i) => call("max", "POST", `/chats/${chat}/messages`, { body: `Nr. ${i}` })));
    expect(sent.every((r) => r.statusCode === 201)).toBe(true);
    expect((await app.inject({ method: "GET", url: "/health" })).json()).toEqual({ ok: true });
  });

  it("erlaubt nur Admins die Benutzerverwaltung, Sperren beendet Sitzungen", async () => {
    const eva = await userId("eva");
    expect((await call("max", "PATCH", `/users/${eva}`, { role: "admin" })).statusCode).toBe(403);
    expect((await call("max", "POST", "/users", { username: "x", displayName: "X", password: "12345678" })).statusCode).toBe(403);
    expect((await call("chef", "POST", "/users", { username: "eva", displayName: "E", password: "12345678" })).statusCode).toBe(409);
    expect((await call("chef", "POST", "/users", { username: "neu", displayName: "N", password: "kurz" })).statusCode).toBe(400);
    expect((await call("chef", "PATCH", `/users/${eva}`, { active: false })).statusCode).toBe(200);
    expect((await call("eva", "GET", "/me")).statusCode).toBe(401);
    expect((await login("eva", "eva-passwort")).statusCode).toBe(403);
  });

  describe("Werkstattleiter", () => {
    let wl: string;
    beforeEach(async () => {
      const r = await call("chef", "POST", "/users", { username: "wl", displayName: "WL", role: "werkstattleiter", password: "wl-passwort" });
      expect(r.statusCode).toBe(201);
      wl = r.json().id;
      tokens.wl = (await login("wl", "wl-passwort")).json().token;
    });
    const all = (on: boolean) => ({
      canSeeAllProjects: on, canManageProjects: on, canEditCalendar: on, canManageUsers: on,
      canViewOvertime: on, canApproveOvertime: on, canBookTimeOff: on,
    });

    it("darf anfangs alles wie ein Admin, einzelne Funktionen lassen sich abschalten", async () => {
      expect((await call("wl", "GET", "/me")).json()).toMatchObject({ role: "werkstattleiter", ...all(true) });
      const customer = (await call("wl", "POST", "/customers", { name: "Familie W" })).json();
      const max = await userId("max");
      const p = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Kino" })).json();
      const members = (memberIds: string[]) => call("wl", "PUT", `/projects/${p.id}/members`, { allMembers: false, memberIds });
      expect((await call("wl", "GET", "/projects")).json()).toHaveLength(1);
      expect((await members([max])).json().memberIds).toHaveLength(2);
      expect((await call("wl", "POST", "/projects", { customerId: customer.id, name: "Garten", memberIds: [max] })).json().memberIds).toHaveLength(2);

      // nicht mehr alle Projekte: nur noch eigene, und dort bleibt er selbst Mitglied
      await call("chef", "PATCH", `/users/${wl}`, { canSeeAllProjects: false });
      expect((await members([max])).statusCode).toBe(404);
      await call("chef", "PUT", `/projects/${p.id}/members`, { allMembers: false, memberIds: [wl] });
      expect((await members([max])).json().memberIds).toContain(wl);

      await call("chef", "PATCH", `/users/${wl}`, { canManageProjects: false, canManageUsers: false });
      expect((await members([max])).statusCode).toBe(403);
      expect((await call("wl", "POST", "/customers", { name: "X" })).statusCode).toBe(403);
      expect((await call("wl", "POST", "/projects", { customerId: customer.id, name: "X" })).statusCode).toBe(403);
      expect((await call("wl", "GET", `/projects/${p.id}/shares`)).statusCode).toBe(403);
      expect((await call("wl", "DELETE", `/projects/${p.id}/files?path=x`)).statusCode).toBe(403);
      expect((await call("wl", "PATCH", `/users/${max}`, { displayName: "M" })).statusCode).toBe(403);
    });

    it("verwaltet Mitarbeiter, aber keine Admins und Werkstattleiter", async () => {
      const [chef, max] = [await userId("chef"), await userId("max")];
      expect((await call("wl", "PATCH", `/users/${max}`, { role: "projektleiter", canManageProjects: true })).statusCode).toBe(200);
      expect((await call("wl", "POST", `/users/${max}/password`, { password: "neu-gesetzt" })).statusCode).toBe(200);
      expect((await call("wl", "POST", "/users", { username: "neu", displayName: "N", password: "12345678" })).statusCode).toBe(201);
      for (const role of ["admin", "werkstattleiter"]) {
        expect((await call("wl", "PATCH", `/users/${max}`, { role })).statusCode).toBe(403);
        expect((await call("wl", "POST", "/users", { username: "yy", displayName: "Y", role, password: "12345678" })).statusCode).toBe(403);
      }
      for (const id of [chef, wl]) {
        expect((await call("wl", "PATCH", `/users/${id}`, { displayName: "Z" })).statusCode).toBe(403);
        expect((await call("wl", "POST", `/users/${id}/password`, { password: "uebernommen" })).statusCode).toBe(403);
      }
    });

    it("kann über ein anderes Konto keine Rechte bekommen, die er selbst nicht hat", async () => {
      const max = await userId("max");
      await call("chef", "PATCH", `/users/${wl}`, { canSeeAllProjects: false });
      const patch = (body: object) => call("wl", "PATCH", `/users/${max}`, body);
      for (const k of ["canViewOvertime", "canApproveOvertime", "canBookTimeOff", "canSeeAllProjects"]) {
        expect([k, (await patch({ [k]: true })).statusCode]).toEqual([k, 403]);
      }
      expect((await patch({ canEditCalendar: true })).statusCode).toBe(200);
      // unverändert mitgeschickte Schalter stören nicht
      expect((await patch({ displayName: "Max", canViewOvertime: false, canSeeAllProjects: false })).statusCode).toBe(200);
      // vom Admin vergebene Rechte: nicht entziehen, und das Konto nicht per Passwort übernehmen
      await call("chef", "PATCH", `/users/${max}`, { canApproveOvertime: true });
      expect((await patch({ canApproveOvertime: false })).statusCode).toBe(403);
      expect((await call("wl", "POST", `/users/${max}/password`, { password: "uebernommen" })).statusCode).toBe(403);
      await call("chef", "PATCH", `/users/${max}`, { canApproveOvertime: false, canSeeAllProjects: true });
      expect((await call("wl", "POST", `/users/${max}/password`, { password: "uebernommen" })).statusCode).toBe(403);
      expect((await call("chef", "POST", `/users/${max}/password`, { password: "vom-admin-1" })).statusCode).toBe(200);
    });

    it("vergibt die Rolle Projektleiter nur mit deren Rechten und übernimmt kein solches Konto", async () => {
      const [pl, max] = [await userId("pl"), await userId("max")];
      const create = (username: string) => call("wl", "POST", "/users", { username, displayName: "N", role: "projektleiter", password: "12345678" });
      for (const missing of [{ canManageProjects: false, canEditCalendar: true }, { canManageProjects: true, canEditCalendar: false }]) {
        await call("chef", "PATCH", `/users/${wl}`, missing);
        expect((await create("neu")).statusCode).toBe(403);
        expect((await call("wl", "PATCH", `/users/${max}`, { role: "projektleiter" })).statusCode).toBe(403);
        expect((await call("wl", "POST", `/users/${pl}/password`, { password: "uebernommen" })).statusCode).toBe(403);
      }
      // nichts davon ist hängen geblieben, und Alltägliches geht weiter
      expect((await call("chef", "GET", "/users")).json().find((u: { username: string }) => u.username === "neu")).toBeUndefined();
      expect((await call("max", "GET", "/me")).json().role).toBe("mitarbeiter");
      expect((await call("wl", "PATCH", `/users/${pl}`, { role: "projektleiter", displayName: "Paula" })).statusCode).toBe(200);
      expect((await call("wl", "POST", `/users/${max}/password`, { password: "neu-gesetzt" })).statusCode).toBe(200);
      await call("chef", "PATCH", `/users/${wl}`, { canManageProjects: true, canEditCalendar: true });
      expect((await create("neu")).statusCode).toBe(201);
    });

    it("bekommt keine Rechte über ein Konto, dessen Passwort er gesetzt hat", async () => {
      const max = await userId("max");
      await call("wl", "POST", `/users/${max}/password`, { password: "vom-leiter-1" });
      const grant = (body: object) => call("chef", "PATCH", `/users/${max}`, body);
      const refused = await grant({ role: "admin" });
      expect(refused.statusCode).toBe(409);
      expect(refused.json().error).toContain("neues Passwort");
      expect((await grant({ canApproveLeave: true })).statusCode).toBe(409);
      expect((await call("chef", "GET", "/users")).json().find((u: { id: string }) => u.id === max)).toMatchObject({ role: "mitarbeiter", canApproveLeave: false });
      // was er selbst darf, und alles ohne neue Rechte, geht
      expect((await grant({ canViewOvertime: true })).statusCode).toBe(200);
      expect((await grant({ displayName: "Max", canViewOvertime: false })).statusCode).toBe(200);
      // nach einem eigenen Passwort ist der Weg frei, ohne neue Anmeldung
      tokens.max = (await login("max", "vom-leiter-1")).json().token;
      expect((await call("max", "POST", "/me/password", { current: "vom-leiter-1", new: "mein-eigenes" })).statusCode).toBe(200);
      expect((await grant({ canApproveLeave: true })).statusCode).toBe(200);
      expect((await call("max", "GET", "/me")).statusCode).toBe(200);
      // ebenso, wenn der Admin das Passwort setzt
      const eva = await userId("eva");
      await call("wl", "POST", `/users/${eva}/password`, { password: "vom-leiter-2" });
      await call("chef", "POST", `/users/${eva}/password`, { password: "vom-admin-2" });
      expect((await call("chef", "PATCH", `/users/${eva}`, { role: "admin" })).statusCode).toBe(200);
    });

    it("beendet bei neuen Rechten die Anmeldungen, wenn unbekannt ist, wer das Passwort gesetzt hat", async () => {
      const max = await userId("max");
      await db.query("UPDATE users SET password_set_by = NULL WHERE id = $1", [max]);
      await call("chef", "PATCH", `/users/${max}`, { displayName: "Max" });
      expect((await call("max", "GET", "/me")).statusCode).toBe(200);
      expect((await call("chef", "PATCH", `/users/${max}`, { canViewOvertime: true })).statusCode).toBe(200);
      expect((await call("max", "GET", "/me")).statusCode).toBe(401);
      expect((await login("max", "max-passwort")).statusCode).toBe(200);
    });

    it("bekommt die Funktionen mit der Rolle und verliert sie mit ihr", async () => {
      const max = await userId("max");
      const patch = async (body: object) => (await call("chef", "PATCH", `/users/${max}`, body)).json();
      expect(await patch({ role: "werkstattleiter", canManageUsers: false })).toMatchObject({ ...all(true), canManageUsers: false });
      // Rolle unverändert mitgeschickt: Schalter bleiben, wie sie sind
      expect(await patch({ role: "werkstattleiter", notifyOvertime: true })).toMatchObject({ canManageUsers: false, notifyOvertime: true });
      expect(await patch({ role: "mitarbeiter" })).toMatchObject({ ...all(false), notifyOvertime: false });
    });
  });

  describe("Buchhaltung", () => {
    const rights = (on: boolean) => ({ canViewOvertime: on, canBookTimeOff: on, canManageLeave: on });
    const none = { canSeeAllProjects: false, canManageProjects: false, canEditCalendar: false, canManageUsers: false, canApproveOvertime: false, canApproveLeave: false };
    const as = (user: string, method: string, path: string, payload?: object) =>
      app.inject({
        method: method as "GET", url: `/api${path}`, payload,
        headers: { authorization: `Bearer ${tokens[user]}`, "x-rollen": "buchhaltung" },
      });

    it("startet mit ihren drei Rechten, als neues Konto und beim Rollenwechsel", async () => {
      const created = await as("chef", "POST", "/users", { username: "bea", displayName: "Bea", role: "buchhaltung", password: "bea-passwort" });
      expect(created.statusCode).toBe(201);
      expect(created.json()).toMatchObject({ role: "buchhaltung", ...rights(true), ...none });

      const max = await userId("max");
      const patch = async (body: object) => (await as("chef", "PATCH", `/users/${max}`, body)).json();
      expect(await patch({ role: "buchhaltung" })).toMatchObject({ role: "buchhaltung", ...rights(true), ...none });
      // einzeln abschaltbar, und eine unverändert mitgeschickte Rolle schaltet nichts wieder ein
      expect(await patch({ canBookTimeOff: false })).toMatchObject({ canBookTimeOff: false });
      expect(await patch({ role: "buchhaltung" })).toMatchObject({ ...rights(true), canBookTimeOff: false });
      expect(await patch({ role: "werkstattleiter" })).toMatchObject({ canManageUsers: true, canApproveOvertime: true, canManageLeave: false });
      expect(await patch({ role: "buchhaltung", notifyOvertime: true })).toMatchObject({ ...rights(true), ...none });
      expect(await patch({ role: "mitarbeiter" })).toMatchObject({ role: "mitarbeiter", ...rights(false), ...none });
    });

    it("vergibt und ändert nur ein Admin", async () => {
      const [eva, max] = [await userId("eva"), await userId("max")];
      await call("chef", "PATCH", `/users/${eva}`, { role: "werkstattleiter" });
      expect((await call("eva", "PATCH", `/users/${max}`, { role: "buchhaltung" })).statusCode).toBe(403);
      expect((await call("eva", "POST", "/users", { username: "yy", displayName: "Y", role: "buchhaltung", password: "12345678" })).statusCode).toBe(403);
      await call("chef", "PATCH", `/users/${max}`, { role: "buchhaltung" });
      expect((await call("eva", "PATCH", `/users/${max}`, { role: "mitarbeiter" })).statusCode).toBe(403);
      expect((await call("max", "PATCH", `/users/${eva}`, { displayName: "Z" })).statusCode).toBe(403);
    });

    it("erscheint in älteren App-Versionen als Mitarbeiter, damit sie die Antworten lesen können", async () => {
      const max = await userId("max");
      expect((await call("chef", "PATCH", `/users/${max}`, { role: "buchhaltung" })).json().role).toBe("mitarbeiter");
      const role = (r: { json: () => { id: string; role: string }[] }) => r.json().find((u) => u.id === max)?.role;
      expect(role(await call("chef", "GET", "/users"))).toBe("mitarbeiter");
      expect(role(await as("chef", "GET", "/users"))).toBe("buchhaltung");
      expect((await call("max", "GET", "/me")).json()).toMatchObject({ role: "mitarbeiter", ...rights(true) });
      expect((await as("max", "GET", "/me")).json().role).toBe("buchhaltung");
      expect((await login("max", "max-passwort")).json().user.role).toBe("mitarbeiter");
    });
  });

  it("setzt Passwörter: selbst und durch den Admin", async () => {
    expect((await call("max", "POST", "/me/password", { current: "falsch", new: "neues-passwort" })).statusCode).toBe(400);
    expect((await call("max", "POST", "/me/password", { current: "max-passwort", new: "neues-passwort" })).statusCode).toBe(200);
    expect((await login("max", "neues-passwort")).statusCode).toBe(200);
    const max = await userId("max");
    expect((await call("pl", "POST", `/users/${max}/password`, { password: "admin-gesetzt" })).statusCode).toBe(403);
    expect((await call("chef", "POST", `/users/${max}/password`, { password: "admin-gesetzt" })).statusCode).toBe(200);
    expect((await call("max", "GET", "/me")).statusCode).toBe(401);
    expect((await login("max", "admin-gesetzt")).statusCode).toBe(200);
  });

  /** Hält die Zeile des Kontos fest, bis `start` darauf wartet, und führt dann `change` in derselben Transaktion aus */
  const whileLocked = async <T>(id: string, start: () => Promise<T>, change: (c: { query: (sql: string, v: unknown[]) => Promise<unknown> }) => Promise<unknown>) => {
    const c = await db.connect();
    try {
      await c.query("BEGIN");
      await c.query("SELECT 1 FROM users WHERE id = $1 FOR UPDATE", [id]);
      const running = start();
      for (let i = 0; ; i++) {
        const waiting = await db.query("SELECT 1 FROM pg_stat_activity WHERE datname = current_database() AND wait_event_type = 'Lock'");
        if (waiting.rowCount) break;
        if (i > 200) throw new Error("Die Anfrage wartet nicht auf die gesperrte Zeile");
        await new Promise((ok) => setTimeout(ok, 20));
      }
      await change(c);
      await c.query("COMMIT");
      return await running;
    } catch (e) {
      await c.query("ROLLBACK");
      throw e;
    } finally {
      c.release();
    }
  };

  it("lässt eine laufende Anmeldung nach geändertem Passwort oder gesperrtem Konto nicht mehr durch", async () => {
    const max = await userId("max");
    const sessions = async () => (await db.query("SELECT 1 FROM sessions WHERE user_id = $1", [max])).rowCount;
    const before = await sessions();
    const other = await hashPassword("ganz-anderes");
    const r = await whileLocked(max, () => login("max", "max-passwort").then((x) => x), (c) => c.query("UPDATE users SET password_hash = $2 WHERE id = $1", [max, other]));
    expect(r.statusCode).toBe(401);
    const blocked = await whileLocked(max, () => login("max", "ganz-anderes").then((x) => x), (c) => c.query("UPDATE users SET active = false WHERE id = $1", [max]));
    expect(blocked.statusCode).toBe(401);
    expect(await sessions()).toBe(before);
  });

  it("überschreibt ein gerade neu gesetztes Passwort nicht mit dem eigenen", async () => {
    const max = await userId("max");
    const other = await hashPassword("vom-admin-1");
    const r = await whileLocked(max, () => call("max", "POST", "/me/password", { current: "max-passwort", new: "mein-eigenes" }).then((x) => x),
      (c) => c.query("UPDATE users SET password_hash = $2 WHERE id = $1", [max, other]));
    expect(r.statusCode).toBe(409);
    expect((await login("max", "vom-admin-1")).statusCode).toBe(200);
  });

  it("legt ein Projekt mit Ordnern und Mitgliedern an", async () => {
    expect((await call("max", "POST", "/customers", { name: "Familie K" })).statusCode).toBe(403);
    const customer = (await call("pl", "POST", "/customers", { name: "Familie K" })).json();
    const max = await userId("max");
    const res = await call("chef", "POST", "/projects", { customerId: customer.id, name: "Heimkino", memberIds: [max] });
    expect(res.statusCode).toBe(201);
    const p = res.json();
    expect(p.folder).toBe("Familie K/Heimkino");
    expect((await readdir(path.join(root, "Familie K/Heimkino"))).sort()).toEqual(["Fotos", "Kunde"]);
    // gleicher Name: eigener Ordner
    const p2 = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Heimkino" })).json();
    expect(p2.folder).toBe("Familie K/Heimkino (2)");

    // Sichtbarkeit: max sieht es, eva nicht
    expect((await call("max", "GET", "/projects")).json()).toHaveLength(1);
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(0);
    expect((await call("eva", "GET", `/projects/${p.id}`)).statusCode).toBe(404);
    expect((await call("eva", "GET", "/customers")).json()).toHaveLength(0);
  });

  it("Mitglieder legt nur der Admin fest", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Praxis A" })).json();
    const max = await userId("max");
    const p = (await call("pl", "POST", "/projects", { customerId: customer.id, name: "Signage", memberIds: [max] })).json();
    expect(p.memberIds).toHaveLength(1);
    expect((await call("pl", "PUT", `/projects/${p.id}/members`, { allMembers: true, memberIds: [] })).statusCode).toBe(403);
    await call("chef", "PUT", `/projects/${p.id}/members`, { allMembers: true, memberIds: [] });
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(1);
    await call("chef", "PUT", `/projects/${p.id}/members`, { allMembers: false, memberIds: [max] });
    expect((await call("max", "GET", "/projects")).json()).toHaveLength(1);
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(0);
  });

  it("lädt Dateien hoch, listet, liefert aus und löscht", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Villa B" })).json();
    const max = await userId("max");
    const p = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Kino", memberIds: [max] })).json();
    const put = (user: string, file: string, body: Buffer) =>
      app.inject({
        method: "PUT",
        url: `/api/projects/${p.id}/files?path=${encodeURIComponent(file)}`,
        headers: { authorization: `Bearer ${tokens[user]}`, "content-type": "application/octet-stream" },
        payload: body,
      });
    const up = await put("max", "Fotos/Leinwand.jpg", Buffer.from("bild"));
    expect(up.statusCode).toBe(201);
    expect(up.json()).toMatchObject({ name: "Leinwand.jpg", path: "Fotos/Leinwand.jpg", size: 4 });
    expect((await put("max", "Fotos/Leinwand.jpg", Buffer.from("x"))).json().name).toBe("Leinwand (2).jpg");
    // bearbeitetes Foto ersetzt mit ?replace=1 die vorhandene Datei statt „(3)“ anzulegen
    const rep = await app.inject({
      method: "PUT",
      url: `/api/projects/${p.id}/files?path=${encodeURIComponent("Fotos/Leinwand (2).jpg")}&replace=1`,
      headers: { authorization: `Bearer ${tokens.max}`, "content-type": "application/octet-stream" },
      payload: Buffer.from("neu"),
    });
    expect(rep.statusCode).toBe(201);
    expect(rep.json()).toMatchObject({ name: "Leinwand (2).jpg", size: 3 });
    const repDl = await call("max", "GET", `/projects/${p.id}/files/content?path=${encodeURIComponent("Fotos/Leinwand (2).jpg")}`);
    expect(repDl.body).toBe("neu");
    // die alte Fassung bleibt liegen und lässt sich dort nicht überschreiben
    const kept = (await call("max", "GET", `/projects/${p.id}/files?path=${encodeURIComponent("Alte Fassungen/Fotos")}`)).json();
    expect(kept).toHaveLength(1);
    expect(kept[0].name).toMatch(/^Leinwand \(2\) \d{4}-\d\d-\d\d \d\d\.\d\d\.jpg$/);
    const old = (q: string, method: "GET" | "PUT") => app.inject({
      method, url: `/api/projects/${p.id}/files${method === "GET" ? "/content" : ""}?path=${encodeURIComponent(kept[0].path)}${q}`,
      headers: { authorization: `Bearer ${tokens.max}`, "content-type": "application/octet-stream" },
      ...(method === "PUT" ? { payload: Buffer.from("weg") } : {}),
    });
    expect((await old("&replace=1", "PUT")).json().name).toMatch(/\(2\)\.jpg$/);
    expect((await old("", "GET")).body).toBe("x");
    expect((await app.inject({
      method: "PUT",
      url: `/api/projects/${p.id}/files?path=Fotos&replace=1`,
      headers: { authorization: `Bearer ${tokens.max}`, "content-type": "application/octet-stream" },
      payload: Buffer.from("x"),
    })).statusCode).toBe(409);
    expect((await put("max", "../../boese.txt", Buffer.from("x"))).statusCode).toBe(400);
    expect((await put("max", "Fotos/gross.bin", Buffer.alloc(2 * 1024 * 1024))).statusCode).toBe(413);
    expect((await put("eva", "Fotos/x.jpg", Buffer.from("x"))).statusCode).toBe(404);

    const list = (await call("max", "GET", `/projects/${p.id}/files?path=Fotos`)).json();
    expect(list.map((f: { name: string }) => f.name)).toEqual(["Leinwand (2).jpg", "Leinwand.jpg"]);
    const root1 = (await call("max", "GET", `/projects/${p.id}/files`)).json();
    expect(root1.map((f: { name: string; isFolder: boolean }) => [f.name, f.isFolder])).toEqual([["Alte Fassungen", true], ["Fotos", true], ["Kunde", true]]);

    const dl = await call("max", "GET", `/projects/${p.id}/files/content?path=Fotos/Leinwand.jpg`);
    expect(dl.statusCode).toBe(200);
    expect(dl.headers["content-type"]).toBe("image/jpeg");
    expect(dl.body).toBe("bild");

    expect((await call("max", "DELETE", `/projects/${p.id}/files?path=Fotos/Leinwand.jpg`)).statusCode).toBe(403);
    expect((await call("chef", "DELETE", `/projects/${p.id}/files?path=Fotos/Leinwand.jpg`)).statusCode).toBe(200);
    expect((await call("chef", "DELETE", `/projects/${p.id}/files`)).statusCode).toBe(400);
  });

  it("erstellt Kunden-Freigaben mit Passwort und öffentlicher Seite", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Haus M" })).json();
    const p = (await call("pl", "POST", "/projects", { customerId: customer.id, name: "WLAN" })).json();
    await app.inject({
      method: "PUT",
      url: `/api/projects/${p.id}/files?path=${encodeURIComponent("Kunde/Plan.pdf")}`,
      headers: { authorization: `Bearer ${tokens.pl}`, "content-type": "application/octet-stream" },
      payload: Buffer.from("pdf"),
    });
    expect((await call("max", "POST", `/projects/${p.id}/shares`, {})).statusCode).toBe(403);
    expect((await call("pl", "POST", `/projects/${p.id}/shares`, { password: "kurz" })).statusCode).toBe(400);
    expect((await call("pl", "POST", `/projects/${p.id}/shares`, { folder: "Gibtsnicht" })).statusCode).toBe(404);

    // ohne Passwort
    const open = (await call("pl", "POST", `/projects/${p.id}/shares`, { expiresInDays: 30 })).json();
    expect(open.url).toBe(`https://app.example/s/${open.token}`);
    const page = await app.inject({ method: "GET", url: `/s/${open.token}` });
    expect(page.statusCode).toBe(200);
    expect(page.body).toContain("Plan.pdf");
    const file = await app.inject({ method: "GET", url: `/s/${open.token}/datei?path=Plan.pdf` });
    expect(file.body).toBe("pdf");
    expect((await app.inject({ method: "GET", url: `/s/${open.token}/datei?path=../Fotos` })).statusCode).toBe(400);

    // mit Passwort
    const locked = (await call("pl", "POST", `/projects/${p.id}/shares`, { password: "geheim-123" })).json();
    expect((await app.inject({ method: "GET", url: `/s/${locked.token}` })).body).toContain("Passwort");
    expect((await app.inject({ method: "GET", url: `/s/${locked.token}/datei?path=Plan.pdf` })).statusCode).toBe(303);
    const wrong = await app.inject({ method: "POST", url: `/s/${locked.token}`, payload: "password=falsch",
      headers: { "content-type": "application/x-www-form-urlencoded" } });
    expect(wrong.statusCode).toBe(401);
    const ok = await app.inject({ method: "POST", url: `/s/${locked.token}`, payload: "password=geheim-123",
      headers: { "content-type": "application/x-www-form-urlencoded" } });
    expect(ok.statusCode).toBe(303);
    const cookie = String(ok.headers["set-cookie"]).split(";")[0];
    expect((await app.inject({ method: "GET", url: `/s/${locked.token}`, headers: { cookie } })).body).toContain("Plan.pdf");

    // Liste und Zurückziehen
    expect((await call("pl", "GET", `/projects/${p.id}/shares`)).json()).toHaveLength(2);
    await call("pl", "DELETE", `/projects/${p.id}/shares/${open.id}`);
    expect((await app.inject({ method: "GET", url: `/s/${open.token}` })).statusCode).toBe(404);
  });

  describe("Archiv", () => {
    let customer: string;
    let max: string;
    const create = async (user: string, name: string) => {
      const r = await call(user, "POST", "/projects", { customerId: customer, name, memberIds: [max] });
      expect(r.statusCode).toBe(201);
      await call("chef", "PUT", `/projects/${r.json().id}/members`, { allMembers: false, memberIds: [max] });
      return r.json() as { id: string; folder: string };
    };
    const put = (user: string, id: string, file: string) => app.inject({
      method: "PUT", url: `/api/projects/${id}/files?path=${encodeURIComponent(file)}`,
      headers: { authorization: `Bearer ${tokens[user]}`, "content-type": "application/octet-stream" }, payload: Buffer.from("Inhalt"),
    });
    const names = async (user: string, query = "") =>
      (await call(user, "GET", `/projects${query}`)).json().map((p: { name: string }) => p.name).sort();
    beforeEach(async () => {
      customer = (await call("chef", "POST", "/customers", { name: "Familie A" })).json().id;
      max = await userId("max");
    });

    it("dürfen nur Ersteller und Admins, auch Werkstattleiter nur bei eigenen Projekten", async () => {
      await call("chef", "POST", "/users", { username: "wl", displayName: "WL", role: "werkstattleiter", password: "wl-passwort" });
      tokens.wl = (await login("wl", "wl-passwort")).json().token;
      const p = await create("pl", "Kino");
      const can = async (user: string) => (await call(user, "GET", `/projects/${p.id}`)).json().canArchive;
      expect([await can("pl"), await can("chef"), await can("wl"), await can("max")]).toEqual([true, true, false, false]);
      for (const u of ["wl", "max"]) expect((await call(u, "POST", `/projects/${p.id}/archive`)).statusCode).toBe(403);
      expect((await call("eva", "POST", `/projects/${p.id}/archive`)).statusCode).toBe(404);
      expect((await call("pl", "POST", `/projects/${p.id}/archive`)).json()).toMatchObject({ archived: true, canArchive: true });
      for (const u of ["wl", "max"]) expect((await call(u, "POST", `/projects/${p.id}/restore`)).statusCode).toBe(403);
      expect((await call("chef", "POST", `/projects/${p.id}/restore`)).json()).toMatchObject({ archived: false, folder: p.folder });
    });

    it("verschiebt den Ordner ins Archiv, bleibt ansehbar und kommt vollständig zurück", async () => {
      const p = await create("pl", "Kino");
      await create("pl", "Garten");
      await put("max", p.id, "Kunde/Plan.pdf");
      const share = (await call("pl", "POST", `/projects/${p.id}/shares`, { folder: "Kunde" })).json();

      const archived = (await call("pl", "POST", `/projects/${p.id}/archive`)).json();
      expect(archived.folder).toBe("Archiv/Familie A/Kino");
      expect(await readdir(path.join(root, "Archiv/Familie A/Kino/Kunde"))).toEqual(["Plan.pdf"]);
      expect(await readdir(path.join(root, "Familie A"))).toEqual(["Garten"]);
      // aus der Übersicht verschwunden, für die Suche abrufbar
      expect(await names("max")).toEqual(["Garten"]);
      expect(await names("max", "?archiv=1")).toEqual(["Garten", "Kino"]);
      // ansehen ja, ändern nein; Kunden-Link gilt weiter
      expect((await call("max", "GET", `/projects/${p.id}/files/content?path=Kunde/Plan.pdf`)).body).toBe("Inhalt");
      expect((await app.inject({ method: "GET", url: `/s/${share.token}` })).body).toContain("Plan.pdf");
      expect((await put("max", p.id, "Fotos/neu.jpg")).statusCode).toBe(409);
      expect((await call("max", "POST", `/projects/${p.id}/folders`, { path: "Neu" })).statusCode).toBe(409);
      expect((await call("pl", "DELETE", `/projects/${p.id}/files?path=Kunde/Plan.pdf`)).statusCode).toBe(409);
      expect((await call("pl", "PUT", `/projects/${p.id}/contacts`, [])).statusCode).toBe(409);
      expect((await call("pl", "POST", `/projects/${p.id}/shares`, { folder: "Kunde" })).statusCode).toBe(409);
      // zweimal archivieren ändert nichts
      expect((await call("pl", "POST", `/projects/${p.id}/archive`)).json().folder).toBe("Archiv/Familie A/Kino");

      expect((await call("pl", "POST", `/projects/${p.id}/restore`)).json()).toMatchObject({ archived: false, folder: "Familie A/Kino" });
      expect(await readdir(path.join(root, "Familie A/Kino/Kunde"))).toEqual(["Plan.pdf"]);
      expect(await names("max")).toEqual(["Garten", "Kino"]);
      expect((await put("max", p.id, "Fotos/neu.jpg")).statusCode).toBe(201);
    });

    it("überschreibt nie einen vorhandenen Ordner und räumt nur leere Kundenordner weg", async () => {
      const first = await create("pl", "Kino");
      await put("max", first.id, "alt.txt");
      await call("pl", "POST", `/projects/${first.id}/archive`);
      expect(await readdir(root)).toEqual(["Archiv"]);
      const second = await create("pl", "Kino");
      expect(second.folder).toBe("Familie A/Kino");
      expect((await call("pl", "POST", `/projects/${second.id}/archive`)).json().folder).toBe("Archiv/Familie A/Kino (2)");
      expect(await readdir(path.join(root, "Archiv/Familie A/Kino"))).toContain("alt.txt");
      const third = await create("pl", "Kino");
      expect((await call("pl", "POST", `/projects/${first.id}/restore`)).json().folder).toBe("Familie A/Kino (2)");
      expect(third.folder).toBe("Familie A/Kino");
    });

    it("bleibt unverändert, wenn der Ordner fehlt oder das Speichern scheitert", async () => {
      const p = await create("pl", "Kino");
      await db.query(`CREATE FUNCTION nein() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION 'nein'; END $$;
        CREATE TRIGGER nein BEFORE UPDATE ON projects FOR EACH ROW EXECUTE FUNCTION nein()`);
      expect((await call("pl", "POST", `/projects/${p.id}/archive`)).statusCode).toBe(500);
      expect(await readdir(path.join(root, "Familie A"))).toEqual(["Kino"]);
      await db.query("DROP TRIGGER nein ON projects");
      await rm(path.join(root, "Familie A/Kino"), { recursive: true });
      const r = await call("pl", "POST", `/projects/${p.id}/archive`);
      expect(r.statusCode).toBe(409);
      expect(r.json().error).toMatch(/nicht gefunden/);
      expect((await call("pl", "GET", `/projects/${p.id}`)).json().archived).toBe(false);
    });

    it("trennt einen Kunden namens „Archiv“ vom Archivordner", async () => {
      customer = (await call("chef", "POST", "/customers", { name: "archiv" })).json().id;
      expect((await create("pl", "Kino")).folder).toBe("archiv (Kunde)/Kino");
    });
  });

  it("speichert Kundenadresse und Beteiligte des Projekts", async () => {
    const customer = (
      await call("pl", "POST", "/customers", {
        name: "Haus R", address: "Rheinallee 1", zip: "40545", city: "Düsseldorf", phone: "0211 123456",
      })
    ).json();
    expect(customer).toMatchObject({ address: "Rheinallee 1", zip: "40545", city: "Düsseldorf", phone: "0211 123456" });

    const p = (
      await call("pl", "POST", "/projects", {
        customerId: customer.id,
        name: "Neubau",
        contacts: [{ role: "architekt", name: "Clara Muster", company: "Muster Interior", phone: "0211 999" }],
      })
    ).json();
    expect(p.contacts).toMatchObject([{ role: "architekt", name: "Clara Muster", company: "Muster Interior" }]);

    expect((await call("pl", "PUT", `/projects/${p.id}/contacts`, [{ role: "zauberer", name: "X" }])).statusCode).toBe(400);
    const updated = (
      await call("pl", "PUT", `/projects/${p.id}/contacts`, [
        { role: "architekt", name: "Clara Muster" },
        { role: "elektriker", name: "Elektro Schmitz", phone: "0211 555" },
      ])
    ).json();
    expect(updated.contacts.map((k: { role: string }) => k.role)).toEqual(["architekt", "elektriker"]);
    expect((await call("max", "PUT", `/projects/${p.id}/contacts`, [])).statusCode).toBe(403);
  });

  it("legt pro Projekt einen Chat an", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Villa B" })).json();
    await call("pl", "POST", "/projects", { customerId: customer.id, name: "Smarthome" });
    const r = await db.query("SELECT kind, count(*)::int AS n FROM chats GROUP BY kind ORDER BY kind");
    expect(r.rows).toEqual([{ kind: "global", n: 1 }, { kind: "project", n: 1 }]);
  });
  it("Chat: Nachrichten, Anhänge, Reaktionen, Standort und Ungelesen", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Villa B" })).json();
    const max = await userId("max");
    const p = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Kino", memberIds: [max] })).json();

    // Firmen-Chat sehen alle, den Projekt-Chat nur Mitglieder
    const evaChats = (await call("eva", "GET", "/chats")).json();
    expect(evaChats.map((c: { title: string }) => c.title)).toEqual(["Firmen-Chat"]);
    const maxChats = (await call("max", "GET", "/chats")).json();
    expect(maxChats.map((c: { title: string }) => c.title)).toEqual(["Firmen-Chat", "Villa B – Kino"]);
    const global = maxChats[0].id as string;
    const projectChat = (await call("max", "GET", `/projects/${p.id}/chat`)).json();
    expect(projectChat.title).toBe("Villa B – Kino");
    expect((await call("eva", "GET", `/projects/${p.id}/chat`)).statusCode).toBe(404);
    expect((await call("eva", "GET", `/chats/${projectChat.id}/messages`)).statusCode).toBe(404);
    expect((await call("eva", "POST", `/chats/${projectChat.id}/messages`, { body: "Hallo" })).statusCode).toBe(404);

    // Text senden, leere Nachricht ablehnen
    expect((await call("max", "POST", `/chats/${global}/messages`, { body: "  " })).statusCode).toBe(400);
    const m1 = await call("max", "POST", `/chats/${global}/messages`, { body: "Moin zusammen!" });
    expect(m1.statusCode).toBe(201);
    expect(m1.json()).toMatchObject({ body: "Moin zusammen!", userName: "MAX", attachments: [], reactions: {}, location: null });

    // Ungelesen bei den anderen, nicht beim Absender
    const unread = (u: string) =>
      call(u, "GET", "/chats").then((r) => r.json().find((c: { id: string }) => c.id === global));
    expect(await unread("eva")).toMatchObject({ unreadCount: 1, lastMessage: "Moin zusammen!" });
    expect((await unread("max")).unreadCount).toBe(0);
    expect((await call("eva", "POST", `/chats/${global}/read`)).statusCode).toBe(200);
    expect((await unread("eva")).unreadCount).toBe(0);

    // Anhang hochladen und mit der Nachricht senden
    const upload = (user: string, chat: string, name: string, body: Buffer) =>
      app.inject({
        method: "POST",
        url: `/api/chats/${chat}/attachments?name=${encodeURIComponent(name)}`,
        headers: { authorization: `Bearer ${tokens[user]}`, "content-type": "application/octet-stream" },
        payload: body,
      });
    const a = await upload("max", projectChat.id, "Leinwand.jpg", Buffer.from("bild"));
    expect(a.statusCode).toBe(201);
    expect(a.json()).toMatchObject({ kind: "image", fileName: "Leinwand.jpg", size: 4 });
    expect((await upload("max", projectChat.id, "gross.bin", Buffer.alloc(2 * 1024 * 1024))).statusCode).toBe(413);
    expect((await upload("eva", projectChat.id, "x.jpg", Buffer.from("x"))).statusCode).toBe(404);
    // fremde Anhänge kann niemand anders versenden
    expect((await call("chef", "POST", `/chats/${projectChat.id}/messages`, { attachmentIds: [a.json().id] })).statusCode).toBe(400);
    const m2 = (await call("max", "POST", `/chats/${projectChat.id}/messages`, { attachmentIds: [a.json().id] })).json();
    expect(m2.attachments).toEqual([{ id: a.json().id, kind: "image", fileName: "Leinwand.jpg", size: 4 }]);
    const dl = await call("chef", "GET", `/chats/${projectChat.id}/attachments/${a.json().id}`);
    expect(dl.statusCode).toBe(200);
    expect(dl.headers["content-type"]).toBe("image/jpeg");
    expect(dl.body).toBe("bild");
    expect((await call("eva", "GET", `/chats/${projectChat.id}/attachments/${a.json().id}`)).statusCode).toBe(404);
    const chefProject = (await call("chef", "GET", "/chats")).json().find((c: { id: string }) => c.id === projectChat.id);
    expect(chefProject).toMatchObject({ lastMessage: "📷 Foto", unreadCount: 1 });

    // Standort teilen
    const loc = (await call("chef", "POST", `/chats/${global}/messages`, {
      location: { latitude: 51.23, longitude: 6.77, address: "Musterstraße 1" },
    })).json();
    expect(loc.location).toEqual({ latitude: 51.23, longitude: 6.77, address: "Musterstraße 1" });
    expect((await unread("eva")).lastMessage).toBe("📍 Standort");

    // Reaktionen an- und abschalten
    const react = (u: string) => call(u, "POST", `/chats/${global}/messages/${m1.json().id}/reactions`, { emoji: "👍" });
    await react("eva");
    expect((await react("chef")).json().reactions).toEqual({ "👍": ["EVA", "chef"] });
    expect((await react("eva")).json().reactions).toEqual({ "👍": ["chef"] });

    const list = (await call("eva", "GET", `/chats/${global}/messages`)).json();
    expect(list.map((m: { body: string }) => m.body)).toEqual(["Moin zusammen!", ""]);
  });

  describe("Bereich „Daten“ und Netzlaufwerk", () => {
    const put = (user: string, file: string, body: string) =>
      app.inject({
        method: "PUT",
        url: `/api/daten/files?path=${encodeURIComponent(file)}`,
        headers: { authorization: `Bearer ${tokens[user]}`, "content-type": "application/octet-stream" },
        payload: Buffer.from(body),
      });
    const list = async (sub = "") => (await call("max", "GET", `/daten/files?path=${encodeURIComponent(sub)}`)).json();

    it("zeigt alle Mitarbeiter dieselben Ordner, löschen nur mit Recht", async () => {
      expect((await app.inject({ method: "GET", url: "/api/daten/files" })).statusCode).toBe(401);
      expect(await list()).toEqual([]);
      expect(await readdir(root)).toEqual(["Daten"]);
      expect((await call("max", "POST", "/daten/folders", { path: "Vorlagen/Verträge" })).statusCode).toBe(201);
      expect((await put("max", "Vorlagen/Verträge/Muster.pdf", "pdf")).statusCode).toBe(201);
      expect(await readdir(path.join(root, "Daten/Vorlagen/Verträge"))).toEqual(["Muster.pdf"]);
      expect((await call("eva", "GET", `/daten/files/content?path=${encodeURIComponent("Vorlagen/Verträge/Muster.pdf")}`)).body).toBe("pdf");
      expect((await call("max", "DELETE", "/daten/files?path=Vorlagen")).statusCode).toBe(403);
      expect((await call("pl", "DELETE", "/daten/files?path=Vorlagen")).statusCode).toBe(200);
      expect((await call("chef", "DELETE", "/daten/files")).statusCode).toBe(400);
    });

    it("öffnet Dateien, die über das Netzlaufwerk abgelegt wurden, unter ihrem echten Namen", async () => {
      const dir = "Pla\u0308ne  2026"; // zerlegter Umlaut (Mac) und doppeltes Leerzeichen
      const long = `${"x".repeat(150)}.txt`;
      await mkdir(path.join(root, "Daten", dir), { recursive: true });
      for (const n of ["A  +  B #1 100%.pdf", long, "Thumbs.db", ".DS_Store", "~$Brief.docx", "desktop.ini"]) {
        await writeFile(path.join(root, "Daten", dir, n), n);
      }
      await symlink("/etc", path.join(root, "Daten", dir, "raus"));
      expect((await list())[0].path).toBe(dir);
      const files = await list(dir.normalize("NFC"));
      expect(files.map((f: { name: string }) => f.name)).toEqual(["A  +  B #1 100%.pdf", long]);
      for (const f of files) {
        const r = await call("max", "GET", `/daten/files/content?path=${encodeURIComponent(f.path)}`);
        expect(r.statusCode).toBe(200);
        expect(r.body).toBe(f.name);
      }
      expect((await put("max", `${dir}/neu.txt`, "x")).json().path).toBe(`${dir}/neu.txt`);
      expect(await readdir(path.join(root, "Daten"))).toEqual([dir]);
      expect((await call("max", "GET", `/daten/files?path=${encodeURIComponent(`${dir}/raus`)}`)).statusCode).toBe(404);
      expect((await call("max", "GET", `/daten/files?path=${encodeURIComponent("../")}`)).statusCode).toBe(400);
    });

    it("trennt einen Kunden namens „Daten“ vom Bereich „Daten“", async () => {
      const c = (await call("chef", "POST", "/customers", { name: "daten" })).json();
      const p = (await call("chef", "POST", "/projects", { customerId: c.id, name: "Kino" })).json();
      expect(p.folder).toBe("daten (Kunde)/Kino");
      expect(await list()).toEqual([]);
    });
  });
});
