import { randomInt } from "node:crypto";
import type { AppUser } from "./auth.js";
import { tx, type Db } from "./db.js";
import { sha256 } from "./password.js";
import { matchingStep, newSecret, setupLink } from "./totp.js";

/** Gemeinsamer Schlüssel der Administratoren, dessen Codes Mitarbeiter bei einer neuen Anmeldung brauchen */
const STAFF = "mitarbeiter";
export type Entry = "own" | "staff";
/** Woher der Code kommt: aus der eigenen Authenticator-App oder von einem Administrator */
export type CodeSource = "own" | "admin";

const RECOVERY_CODES = 8;
/** Ohne leicht verwechselbare Zeichen (0/O, 1/I/L) */
const LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789";
const plain = (code: string) => code.toUpperCase().replace(/[^A-Z0-9]/g, "");
const newRecoveryCode = () => {
  const c = Array.from({ length: 10 }, () => LETTERS[randomInt(LETTERS.length)]).join("");
  return `${c.slice(0, 5)}-${c.slice(5)}`;
};

type Person = Pick<AppUser, "id" | "role" | "username">;

/**
 * Zwei-Faktor-Anmeldung: Administratoren haben einen eigenen Eintrag in ihrer Authenticator-App. Alle anderen fragen
 * bei einer neuen Anmeldung einen Administrator nach dem Code aus dem gemeinsamen Eintrag „Mitarbeiter“.
 */
export class TwoFactor {
  constructor(private db: Db) {}

  private scope = (entry: Entry, user: Person) => (entry === "staff" ? STAFF : user.id);

  private async secret(scope: string): Promise<string | undefined> {
    return (await this.db.query("SELECT secret FROM totp_secrets WHERE scope = $1", [scope])).rows[0]?.secret ?? undefined;
  }

  async required(): Promise<boolean> {
    return (await this.db.query("SELECT code_required FROM security_settings")).rows[0]?.code_required === true;
  }

  /** Welcher Code bei einer neuen Anmeldung nötig ist; undefined = keiner */
  async needed(user: Person): Promise<CodeSource | undefined> {
    // Wer als Administrator einen eigenen Eintrag hat, braucht ihn immer, auch wenn die Pflicht für alle noch aus ist
    if (user.role === "admin" && (await this.secret(user.id))) return "own";
    return (await this.required()) ? "admin" : undefined;
  }

  async check(user: Person, source: CodeSource, code: string): Promise<boolean> {
    const scope = source === "own" ? user.id : STAFF;
    if (await this.useCode(scope, await this.secret(scope), code)) return true;
    if (source !== "own") return false;
    const r = await this.db.query("DELETE FROM recovery_codes WHERE user_id = $1 AND code_hash = $2", [user.id, sha256(plain(code))]);
    return !!r.rowCount;
  }

  /** Richtig und noch nicht benutzt? Danach ist der Code verbraucht. */
  private async useCode(scope: string, secret: string | undefined, code: string): Promise<boolean> {
    const step = secret && matchingStep(secret, code.replace(/\s/g, ""));
    if (!step) return false;
    await this.db.query("DELETE FROM totp_used WHERE used_at < now() - interval '1 hour'");
    const r = await this.db.query("INSERT INTO totp_used (scope, step) VALUES ($1, $2) ON CONFLICT DO NOTHING", [scope, step]);
    return !!r.rowCount;
  }

  // ---------- Einrichten ----------

  async status(user: Person) {
    const [admins, staff, codes, required] = await Promise.all([
      this.db.query(
        `SELECT u.id, u.display_name AS "displayName", t.secret IS NOT NULL AS enabled
         FROM users u LEFT JOIN totp_secrets t ON t.scope = u.id::text
         WHERE u.role = 'admin' AND u.active ORDER BY u.display_name`),
      this.secret(STAFF),
      this.db.query("SELECT count(*)::int AS n FROM recovery_codes WHERE user_id = $1", [user.id]),
      this.required(),
    ]);
    return {
      own: admins.rows.some((a) => a.id === user.id && a.enabled),
      staff: !!staff,
      required,
      recoveryCodesLeft: codes.rows[0].n as number,
      admins: admins.rows as { id: string; displayName: string; enabled: boolean }[],
    };
  }

  /** Beginnt einen neuen Eintrag. Der bisherige gilt weiter, bis der neue mit einem Code bestätigt ist. */
  async start(entry: Entry, user: Person) {
    const secret = newSecret();
    await this.db.query(
      `INSERT INTO totp_secrets (scope, pending, created_by) VALUES ($1, $2, $3)
       ON CONFLICT (scope) DO UPDATE SET pending = $2, created_by = $3`, [this.scope(entry, user), secret, user.id]);
    return this.link(entry, user, secret);
  }

  /** Den gemeinsamen Eintrag noch einmal zeigen, damit ihn auch die anderen Administratoren anlegen können */
  async showStaff(user: Person) {
    const secret = await this.secret(STAFF);
    return secret ? this.link("staff", user, secret) : undefined;
  }

  private link = (entry: Entry, user: Person, secret: string) =>
    ({ secret, url: setupLink(secret, entry === "staff" ? "Mitarbeiter" : user.username) });

  /** Bestätigt den neuen Eintrag; beim eigenen gibt es frische Notfall-Codes dazu. */
  async confirm(entry: Entry, user: Person, code: string): Promise<{ recoveryCodes: string[] } | undefined> {
    const scope = this.scope(entry, user);
    const pending = (await this.db.query("SELECT pending FROM totp_secrets WHERE scope = $1", [scope])).rows[0]?.pending as string | null;
    if (!pending || !matchingStep(pending, code.replace(/\s/g, ""))) return undefined;
    const recoveryCodes = entry === "own" ? Array.from({ length: RECOVERY_CODES }, newRecoveryCode) : [];
    await tx(this.db, async (c) => {
      await c.query("UPDATE totp_secrets SET secret = pending, pending = NULL, created_at = now() WHERE scope = $1 AND pending = $2", [scope, pending]);
      if (entry === "own") await c.query("DELETE FROM recovery_codes WHERE user_id = $1", [user.id]);
      for (const r of recoveryCodes) await c.query("INSERT INTO recovery_codes (user_id, code_hash) VALUES ($1, $2)", [user.id, sha256(plain(r))]);
    });
    return { recoveryCodes };
  }

  /** Eigener Eintrag weg, z. B. nach verlorenem Handy oder wenn jemand kein Administrator mehr ist */
  async reset(userId: string) {
    await this.db.query("DELETE FROM totp_secrets WHERE scope = $1", [userId]);
    await this.db.query("DELETE FROM recovery_codes WHERE user_id = $1", [userId]);
  }

  /** Pflicht für alle ein- oder ausschalten; liefert den Grund, wenn es noch nicht geht. */
  async setRequired(user: Person, on: boolean): Promise<string | undefined> {
    if (on) {
      const s = await this.status(user);
      if (!s.staff) return "Zuerst den Eintrag „Mitarbeiter“ einrichten";
      const missing = s.admins.filter((a) => !a.enabled).map((a) => a.displayName);
      if (missing.length) return `Diese Administratoren haben noch keinen eigenen Eintrag: ${missing.join(", ")}`;
    }
    await this.db.query("UPDATE security_settings SET code_required = $1", [on]);
    return undefined;
  }
}
