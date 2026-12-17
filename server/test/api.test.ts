import { afterAll, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { FakeOpenCloud } from "./fake-opencloud.js";

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");
let oc: FakeOpenCloud;
let app: ReturnType<typeof buildApp>;

const call = (token: string, method: string, path: string, payload?: unknown) =>
  app.inject({ method: method as "GET", url: `/api${path}`, headers: { authorization: `Bearer ${token}` }, payload: payload as object });

describe.skipIf(!url)("API", () => {
  beforeEach(async () => {
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    oc = new FakeOpenCloud();
    for (const u of ["chef", "pl", "max", "eva"]) oc.addUser(u);
    app = buildApp({ db, oc, config: { ADMIN_USERNAMES: ["chef"], PROJECT_FOLDERS: ["Fotos", "Kunde"] } });
    // alle einmal anmelden, Rollen setzen
    for (const u of ["chef", "pl", "max", "eva"]) await call(u, "GET", "/me");
    const pl = (await call("chef", "GET", "/users")).json().find((u: { username: string }) => u.username === "pl");
    await call("chef", "PATCH", `/users/${pl.id}`, { role: "projektleiter" });
  });
  afterAll(() => db.end());

  const userId = async (username: string) =>
    (await call("chef", "GET", "/users")).json().find((u: { username: string }) => u.username === username).id as string;

  it("lehnt Anfragen ohne gültiges Token ab", async () => {
    expect((await app.inject({ method: "GET", url: "/api/me" })).statusCode).toBe(401);
    expect((await call("unbekannt", "GET", "/me")).statusCode).toBe(401);
  });

  it("legt Mitarbeiter beim ersten Login an und macht konfigurierte Admins zu Admins", async () => {
    expect((await call("chef", "GET", "/me")).json().role).toBe("admin");
    expect((await call("max", "GET", "/me")).json().role).toBe("mitarbeiter");
    expect((await call("pl", "GET", "/me")).json().role).toBe("projektleiter");
  });

  it("erlaubt nur Admins die Benutzerverwaltung", async () => {
    const eva = await userId("eva");
    expect((await call("max", "PATCH", `/users/${eva}`, { role: "admin" })).statusCode).toBe(403);
    expect((await call("chef", "PATCH", `/users/${eva}`, { active: false })).statusCode).toBe(200);
    expect((await call("eva", "GET", "/me")).statusCode).toBe(403);
  });

  it("legt ein Projekt mit OpenCloud-Space, Ordnern und Mitgliedern an", async () => {
    expect((await call("max", "POST", "/customers", { name: "Familie K" })).statusCode).toBe(403);
    const customer = (await call("pl", "POST", "/customers", { name: "Familie K" })).json();
    const max = await userId("max");
    const res = await call("chef", "POST", "/projects", { customerId: customer.id, name: "Heimkino", memberIds: [max] });
    expect(res.statusCode).toBe(201);
    const p = res.json();
    expect(p.syncError).toBeUndefined();
    const space = oc.spaces.get(p.opencloudDriveId)!;
    expect(space.name).toBe("Familie K – Heimkino");
    expect(space.folders).toEqual(["Fotos", "Kunde"]);
    expect(oc.memberIds(p.opencloudDriveId)).toEqual(["oc-chef", "oc-max"]);

    // Sichtbarkeit: max sieht es, eva nicht
    expect((await call("max", "GET", "/projects")).json()).toHaveLength(1);
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(0);
    expect((await call("eva", "GET", `/projects/${p.id}`)).statusCode).toBe(404);
    expect((await call("eva", "GET", "/customers")).json()).toHaveLength(0);
    expect((await call("chef", "GET", "/projects")).json()).toHaveLength(1);
  });

  it("gleicht Mitglieder mit OpenCloud ab, auch für 'alle Mitarbeiter'", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Praxis A" })).json();
    const max = await userId("max");
    // Projektleiter dürfen keine Mitglieder festlegen: nur der Ersteller wird Mitglied
    const p = (await call("pl", "POST", "/projects", { customerId: customer.id, name: "Signage", memberIds: [max] })).json();
    expect(p.memberIds).toHaveLength(1);
    expect(oc.memberIds(p.opencloudDriveId)).toEqual(["oc-pl"]);

    expect((await call("max", "PUT", `/projects/${p.id}/members`, { allMembers: true, memberIds: [] })).statusCode).toBe(403);
    expect((await call("pl", "PUT", `/projects/${p.id}/members`, { allMembers: true, memberIds: [] })).statusCode).toBe(403);

    await call("chef", "PUT", `/projects/${p.id}/members`, { allMembers: true, memberIds: [] });
    expect(oc.memberIds(p.opencloudDriveId)).toEqual(["oc-chef", "oc-eva", "oc-max", "oc-pl"]);
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(1);

    await call("chef", "PUT", `/projects/${p.id}/members`, { allMembers: false, memberIds: [max] });
    expect(oc.memberIds(p.opencloudDriveId)).toEqual(["oc-max", "oc-pl"]);
    expect((await call("max", "GET", "/projects")).json()).toHaveLength(1);
    expect((await call("eva", "GET", "/projects")).json()).toHaveLength(0);
  });

  it("erstellt Kunden-Freigaben mit Passwort", async () => {
    const customer = (await call("pl", "POST", "/customers", { name: "Haus M" })).json();
    const p = (await call("pl", "POST", "/projects", { customerId: customer.id, name: "WLAN" })).json();
    expect((await call("pl", "POST", `/projects/${p.id}/shares`, { password: "kurz" })).statusCode).toBe(400);
    const res = await call("pl", "POST", `/projects/${p.id}/shares`, { password: "geheim-123" });
    expect(res.statusCode).toBe(201);
    expect(oc.links).toEqual([{ driveId: p.opencloudDriveId, folder: "Kunde", password: "geheim-123" }]);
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
        contacts: [{ role: "architekt", name: "Anna Lomann", company: "lomann interior", phone: "0211 999" }],
      })
    ).json();
    expect(p.contacts).toMatchObject([{ role: "architekt", name: "Anna Lomann", company: "lomann interior" }]);

    expect((await call("pl", "PUT", `/projects/${p.id}/contacts`, [{ role: "zauberer", name: "X" }])).statusCode).toBe(400);
    const updated = (
      await call("pl", "PUT", `/projects/${p.id}/contacts`, [
        { role: "architekt", name: "Anna Lomann" },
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
});
