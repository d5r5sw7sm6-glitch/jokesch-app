import { mkdir, mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { afterAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "../src/app.js";
import { ensureAdmin } from "../src/auth.js";
import { createDb } from "../src/db.js";
import { migrate } from "../src/migrate.js";
import { News } from "../src/news.js";
import { Storage } from "../src/storage.js";
import { base32, codeAt, fromBase32, matchingStep, setupLink, stepAt } from "../src/totp.js";

describe("Einmal-Codes", () => {
  it("rechnet wie in RFC 6238 vorgegeben", () => {
    const secret = base32(Buffer.from("12345678901234567890"));
    expect(secret).toBe("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ");
    expect(fromBase32(secret).toString()).toBe("12345678901234567890");
    expect(codeAt(secret, stepAt(59_000))).toBe("287082");
    expect(codeAt(secret, stepAt(1_111_111_109_000))).toBe("081804");
    expect(codeAt(secret, stepAt(20_000_000_000_000))).toBe("353130");
  });

  it("lässt nur das vorige und das nächste Zeitfenster zu", () => {
    const secret = base32(Buffer.from("12345678901234567890"));
    const now = 1_111_111_109_000;
    for (const d of [-1, 0, 1]) expect(matchingStep(secret, codeAt(secret, stepAt(now) + d), now)).toBe(stepAt(now) + d);
    for (const d of [-2, 2]) expect(matchingStep(secret, codeAt(secret, stepAt(now) + d), now)).toBeUndefined();
    expect(matchingStep(secret, "12345", now)).toBeUndefined();
  });

  it("baut den Link für die Authenticator-App", () => {
    expect(setupLink("ABC", "chef")).toBe("otpauth://totp/Jokesch%20App:chef?secret=ABC&issuer=Jokesch%20App&algorithm=SHA1&digits=6&period=30");
  });
});

const url = process.env.TEST_DATABASE_URL;
const db = createDb(url ?? "postgres://invalid");

describe.skipIf(!url)("Sicherheit", () => {
  let app: ReturnType<typeof buildApp>;
  let news: News;
  let root = "";
  const sent: { token: string; payload: object }[] = [];
  const tokens: Record<string, string> = {};
  const call = (user: string, method: string, path: string, payload?: unknown) => app.inject({
    method: method as "GET", url: `/api${path}`, headers: { authorization: `Bearer ${tokens[user] ?? user}` }, payload: payload as object,
  });
  const login = (username: string, password: string, code?: string, ip = "198.51.100.1") => app.inject({
    method: "POST", url: "/api/auth/login", headers: { "x-forwarded-for": ip }, payload: { username, password, code },
  });
  const pw = (u: string) => `${u}-passwort`;
  /** Richtiger Code, `step` Zeitfenster neben dem aktuellen (jeder gilt nur einmal) */
  const code = (secret: string, step = 0) => codeAt(secret, stepAt(Date.now()) + step);
  const setup = async (user: string, entry: "own" | "staff") => {
    const { secret } = (await call(user, "POST", "/security/two-factor/start", { entry, password: pw(user) })).json();
    const r = await call(user, "POST", "/security/two-factor/confirm", { entry, code: code(secret) });
    expect(r.statusCode).toBe(200);
    return { secret: secret as string, recoveryCodes: r.json().recoveryCodes as string[] };
  };

  beforeEach(async () => {
    // Mitteilungen des vorigen Tests laufen im Hintergrund: erst fertig werden lassen, sonst sperren sie die Tabellen
    await news?.idle();
    await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
    await migrate(db);
    if (root) await rm(root, { recursive: true, force: true });
    root = await mkdtemp(path.join(tmpdir(), "jokesch-"));
    sent.length = 0;
    news = new News(db, { send: async (m) => { sent.push(m); return true; } });
    app = buildApp({ db, storage: new Storage(root), config: { PROJECT_FOLDERS: ["Kunde"], MAX_UPLOAD_MB: 1, PUBLIC_URL: "https://app.example" }, news });
    await ensureAdmin(db, "chef", pw("chef"));
    tokens.chef = (await login("chef", pw("chef"))).json().token;
    for (const [u, role] of [["ada", "admin"], ["leit", "werkstattleiter"], ["eva", "mitarbeiter"]] as const) {
      expect((await call("chef", "POST", "/users", { username: u, displayName: u.toUpperCase(), role, password: pw(u) })).statusCode).toBe(201);
      tokens[u] = (await login(u, pw(u))).json().token;
    }
  });
  afterAll(async () => {
    await db.end();
    if (root) await rm(root, { recursive: true, force: true });
  });

  describe("Zwei-Faktor-Anmeldung", () => {
    it("ist nur für Administratoren einzurichten und nur mit dem eigenen Passwort", async () => {
      for (const u of ["leit", "eva"]) {
        expect((await call(u, "GET", "/security/two-factor")).statusCode).toBe(403);
        expect((await call(u, "POST", "/security/two-factor/start", { entry: "staff", password: pw(u) })).statusCode).toBe(403);
        expect((await call(u, "GET", "/security/blocked-addresses")).statusCode).toBe(403);
      }
      const wrong = await call("chef", "POST", "/security/two-factor/start", { entry: "own", password: "falsch" });
      expect(wrong.statusCode).toBe(400);
      expect(wrong.body).not.toContain("secret");
    });

    it("verlangt vom Administrator erst nach der Bestätigung einen Code, jeder gilt einmal", async () => {
      const { secret } = (await call("chef", "POST", "/security/two-factor/start", { entry: "own", password: pw("chef") })).json();
      // Noch nicht bestätigt: niemand sperrt sich mit einem halb eingerichteten Eintrag aus
      expect((await login("chef", pw("chef"))).statusCode).toBe(200);
      const other = String((Number(code(secret)) + 1) % 1_000_000).padStart(6, "0");
      expect((await call("chef", "POST", "/security/two-factor/confirm", { entry: "own", code: other })).statusCode).toBe(400);
      expect((await call("chef", "POST", "/security/two-factor/confirm", { entry: "own", code: code(secret) })).json().recoveryCodes).toHaveLength(8);

      const asked = await login("chef", pw("chef"));
      expect(asked.statusCode).toBe(401);
      expect(asked.json().codeRequired).toBe("own");
      // Mit falschem Passwort verrät der Server nicht, dass ein Code nötig wäre
      expect((await login("chef", "falsch")).json().codeRequired).toBeUndefined();
      const good = code(secret);
      expect((await login("chef", pw("chef"), `${good.slice(0, 3)} ${good.slice(3)}`)).statusCode).toBe(200);
      expect((await login("chef", pw("chef"), good)).statusCode).toBe(401);
      // Bestehende Anmeldungen und die anderen bleiben, wie sie sind
      expect((await call("chef", "GET", "/me")).statusCode).toBe(200);
      expect((await login("eva", pw("eva"))).statusCode).toBe(200);
    });

    it("nimmt denselben Code auch gleichzeitig nur einmal an", async () => {
      const { secret } = await setup("chef", "own");
      const c = code(secret);
      const all = await Promise.all([1, 2, 3, 4].map((n) => login("chef", pw("chef"), c, `198.51.100.${n}`)));
      expect(all.filter((r) => r.statusCode === 200)).toHaveLength(1);
    });

    it("lässt Notfall-Codes einmal gelten und einen anderen Administrator zurücksetzen", async () => {
      const { recoveryCodes } = await setup("chef", "own");
      expect((await login("chef", pw("chef"), recoveryCodes[0]!.toLowerCase())).statusCode).toBe(200);
      expect((await login("chef", pw("chef"), recoveryCodes[0])).statusCode).toBe(401);
      expect((await call("chef", "GET", "/security/two-factor")).json()).toMatchObject({ own: true, recoveryCodesLeft: 7 });
      const chef = (await call("chef", "GET", "/me")).json().id;
      expect((await call("chef", "POST", "/security/two-factor/reset", { userId: chef, password: pw("chef") })).statusCode).toBe(400);
      expect((await call("chef", "POST", "/security/two-factor/reset", { userId: chef.toUpperCase(), password: pw("chef") })).statusCode).toBe(400);
      expect((await call("ada", "POST", "/security/two-factor/reset", { userId: chef, password: pw("ada") })).statusCode).toBe(200);
      expect((await login("chef", pw("chef"))).statusCode).toBe(200);
      expect((await login("chef", pw("chef"), recoveryCodes[1])).statusCode).toBe(200); // Code wird nicht mehr gebraucht
    });

    it("schaltet die Pflicht erst ein, wenn alle Administratoren so weit sind", async () => {
      const required = (on: boolean) => call("chef", "PUT", "/security/two-factor/required", { required: on, password: pw("chef") });
      expect((await required(true)).statusCode).toBe(409);
      const { secret } = await setup("chef", "staff");
      await setup("chef", "own");
      const missing = await required(true);
      expect(missing.statusCode).toBe(409);
      expect(missing.json().error).toContain("ADA");
      expect((await call("ada", "POST", "/security/two-factor/staff", { password: pw("ada") })).json().secret).toBe(secret);
      await setup("ada", "own");
      expect((await login("eva", pw("eva"))).statusCode).toBe(200);
      expect((await required(true)).json().required).toBe(true);

      const asked = await login("eva", pw("eva"));
      expect(asked.json().codeRequired).toBe("admin");
      expect((await login("eva", pw("eva"), code(secret))).statusCode).toBe(200);
      // Der eine Code reicht nicht für ein zweites Gerät, und nicht für einen Administrator
      expect((await login("leit", pw("leit"), code(secret))).statusCode).toBe(401);
      expect((await login("chef", pw("chef"), code(secret, 1))).statusCode).toBe(401);
      expect((await login("leit", pw("leit"), code(secret, 1))).statusCode).toBe(200);
      expect((await required(false)).statusCode).toBe(200);
      expect((await login("eva", pw("eva"))).statusCode).toBe(200);
    });

    it("begrenzt falsche Codes, auch wenn das Passwort dazwischen immer wieder stimmt", async () => {
      await setup("chef", "own");
      let last = 0;
      for (let i = 0; i < 12; i++) {
        await login("chef", pw("chef"), undefined, `198.51.100.${i}`);
        last = (await login("chef", pw("chef"), "abcdef", `198.51.100.${i}`)).statusCode;
      }
      expect(last).toBe(429);
    });

    it("nimmt dem früheren Administrator seinen Eintrag", async () => {
      await setup("ada", "own");
      const ada = (await call("ada", "GET", "/me")).json().id;
      await call("chef", "PATCH", `/users/${ada}`, { role: "mitarbeiter" });
      expect((await login("ada", pw("ada"))).statusCode).toBe(200);
    });

    it("fragt auch auf der Freigabeseite nach dem Code", async () => {
      const { secret } = await setup("chef", "own");
      const form = (c = "") => app.inject({
        method: "POST", url: "/freigabe/anmelden", headers: { "content-type": "application/x-www-form-urlencoded", "x-forwarded-for": "198.51.100.1" },
        payload: `username=chef&password=${pw("chef")}&code=${c}`,
      });
      const asked = await form();
      expect(asked.statusCode).toBe(401);
      expect(asked.body).toContain('name="code"');
      expect(asked.body).toContain('value="chef"');
      expect(asked.body).not.toContain(pw("chef"));
      expect((await form(code(secret))).statusCode).toBe(303);
    });
  });

  describe("Sperre von Adressen", () => {
    const bad = "203.0.113.7";
    const fail = async (n: number, ip = bad) => { for (let i = 0; i < n; i++) await login(`name${i}`, "falsch", undefined, ip); };

    it("sperrt nach 10 falschen Anmeldungen für 24 Stunden, auch über mehrere Namen", async () => {
      await fail(9);
      expect((await login("eva", pw("eva"), undefined, bad)).statusCode).toBe(200);
      await login("eva", "falsch", undefined, bad);
      const r = await login("eva", pw("eva"), undefined, bad);
      expect(r.statusCode).toBe(429);
      expect(r.json().error).toContain("gesperrt");
      // Andere Adressen und wer schon angemeldet ist, merken nichts davon
      expect((await login("eva", pw("eva"))).statusCode).toBe(200);
      const me = await app.inject({ method: "GET", url: "/api/me", headers: { authorization: `Bearer ${tokens.eva}`, "x-forwarded-for": bad } });
      expect(me.statusCode).toBe(200);
      const hours = (await db.query("SELECT extract(epoch FROM until - now()) / 3600 AS h FROM blocked_addresses")).rows[0].h;
      expect(Number(hours)).toBeCloseTo(24, 1);
      await db.query("UPDATE blocked_addresses SET until = now() - interval '1 second'; UPDATE login_attempts SET at = now() - interval '25 hours'");
      vi.useFakeTimers({ now: Date.now() + 16 * 60_000, toFake: ["Date"] });
      expect((await login("eva", pw("eva"), undefined, bad)).statusCode).toBe(200);
      vi.useRealTimers();
    });

    it("lässt auch gleichzeitig nur 10 Versuche zu", async () => {
      const r = await Promise.all(Array.from({ length: 40 }, (_, i) => login(`n${i}`, "falsch", undefined, bad)));
      expect(r.filter((x) => x.statusCode === 401)).toHaveLength(10);
    });

    it("meldet es den Administratoren und lässt sich in der App aufheben", async () => {
      for (const u of ["chef", "eva"]) await call(u, "POST", "/devices", { token: (u === "chef" ? "a" : "b").repeat(64), sandbox: false });
      await fail(9);
      await login("eva", "falsch", undefined, bad);
      await news.idle();
      expect(sent.map((m) => m.token[0])).toEqual(["a"]);
      expect(JSON.stringify(sent[0])).toContain(bad);
      const item = (await call("chef", "GET", "/news")).json().items[0];
      expect(item).toMatchObject({ kind: "sicherheit", ref: bad, personal: true });
      expect(item.body).toContain("eva");
      expect((await call("eva", "GET", "/news")).json().total).toBe(0);

      const list = (await call("chef", "GET", "/security/blocked-addresses")).json();
      expect(list).toMatchObject([{ address: bad, reason: "eva" }]);
      expect((await call("eva", "POST", "/security/blocked-addresses/release", { address: bad })).statusCode).toBe(403);
      expect((await call("chef", "POST", "/security/blocked-addresses/release", { address: bad })).statusCode).toBe(200);
      await news.idle();
      expect((await call("ada", "GET", "/news")).json().total).toBe(0);
      expect((await login("eva", pw("eva"), undefined, bad)).statusCode).toBe(200);
      expect((await call("chef", "GET", "/security/blocked-addresses")).json()).toEqual([]);
    });

    it("speichert keine eingegebenen Namen und sperrt nie den eigenen Proxy", async () => {
      await login("mein-geheimes-passwort", "falsch", undefined, bad);
      expect(JSON.stringify((await db.query("SELECT * FROM login_attempts")).rows)).not.toContain("geheim");
      for (let i = 0; i < 12; i++) await app.inject({ method: "POST", url: "/api/auth/login", remoteAddress: "172.18.0.1", payload: { username: `x${i}`, password: "falsch" } });
      expect((await db.query("SELECT 1 FROM blocked_addresses")).rowCount).toBe(0);
    });

    it("zählt auch Passwörter von Kunden-Links", async () => {
      const customer = (await call("chef", "POST", "/customers", { name: "Test" })).json();
      const project = (await call("chef", "POST", "/projects", { customerId: customer.id, name: "Kino" })).json();
      const share = (await call("chef", "POST", `/projects/${project.id}/shares`, { folder: "Kunde", password: "kunden-passwort" })).json();
      const path = new URL(share.url).pathname;
      const open = (password: string, ip: string) => app.inject({
        method: "POST", url: path, headers: { "content-type": "application/x-www-form-urlencoded", "x-forwarded-for": ip }, payload: `password=${password}`,
      });
      await Promise.all(Array.from({ length: 10 }, () => open("falsch", bad)));
      const r = await open("kunden-passwort", bad);
      expect(r.statusCode).toBe(429);
      expect(r.body).toContain("gesperrt");
      expect((await open("kunden-passwort", "198.51.100.9")).statusCode).toBe(303);
    });
  });

  it("sucht in „Daten“ nach Ordner- und Dateinamen in allen Unterordnern", async () => {
    await mkdir(path.join(root, "Daten/Hersteller/Denon/Geräte"), { recursive: true });
    await writeFile(path.join(root, "Daten/Hersteller/Denon/Anleitung AVR.pdf"), "x");
    await writeFile(path.join(root, "Daten/Hersteller/Denon/Geräte/.versteckt AVR.pdf"), "x");
    await mkdir(path.join(root, "Projektordner"), { recursive: true });
    await writeFile(path.join(root, "Projektordner/Anleitung AVR geheim.pdf"), "x");
    const search = async (q: string) => (await call("eva", "GET", `/daten/files/search?q=${encodeURIComponent(q)}`)).json();
    expect(await search("avr anleitung")).toMatchObject({ complete: true, files: [{ path: "Hersteller/Denon/Anleitung AVR.pdf", isFolder: false, size: 1 }] });
    expect((await search("GERATE")).files).toMatchObject([{ path: "Hersteller/Denon/Geräte", isFolder: true }]);
    expect((await search("gibtsnicht")).files).toEqual([]);
    expect((await call("eva", "GET", "/daten/files/search?q=")).statusCode).toBe(400);
    expect((await new Storage(root).search("Daten", "e", 1))).toMatchObject({ complete: false, files: [{ path: "Hersteller" }] });
  });
});
