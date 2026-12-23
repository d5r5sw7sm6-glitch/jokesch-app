import { isIP } from "node:net";
import { tx, type Db } from "./db.js";
import { sha256 } from "./password.js";
import { addressKey, isProxyAddress } from "./throttle.js";

/** So viele falsche Anmeldungen von einer Adresse innerhalb von 24 Stunden, dann ist sie 24 Stunden gesperrt. */
const MAX_FAILED = 10;

export interface BlockedAddress {
  address: string;
  reason: string;
  blockedAt: Date;
  until: Date;
}

export interface Attempt {
  /** Alles richtig: Die Fehlversuche dieser Adresse bei diesem Konto sind vergessen. */
  success(): Promise<void>;
  /** Zählt nicht mit (z. B. Passwort richtig, es fehlt nur noch der Code) */
  cancel(): Promise<void>;
  /** Falsch. `label` ist der Name des Kontos für den Hinweis an die Administratoren, nie der eingegebene Text. */
  wrong(label: string): Promise<void>;
}

const none: Attempt = { success: async () => {}, cancel: async () => {}, wrong: async () => {} };

const time = (d: Date) => new Intl.DateTimeFormat("de-DE", {
  timeZone: "Europe/Berlin", weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit",
}).format(d);

export const blockedText = (until?: Date) => !until ? "Zu viele Versuche auf einmal. Bitte in einer Minute erneut versuchen." :
  `Nach zu vielen falschen Anmeldungen ist diese Internetadresse bis ${time(until)} Uhr gesperrt. Ein Administrator kann die Sperre in der App aufheben.`;

/**
 * Sperrt Adressen nach falschen Anmeldungen. Betroffen sind nur neue Anmeldungen und Passwörter von Kunden-Links;
 * wer schon angemeldet ist, arbeitet normal weiter.
 */
export class AddressGuard {
  constructor(private db: Db, private onBlock: (b: BlockedAddress) => void = () => {}, private onRelease: (address: string) => void = () => {}) {}

  /**
   * Zählt den Versuch, BEVOR etwas geprüft wird, sonst kämen viele gleichzeitige Versuche durch.
   * Ohne `attempt` ist die Adresse gesperrt (bis `until`) oder es laufen gerade zu viele Versuche gleichzeitig.
   */
  async take(ip: string, subject: string): Promise<{ attempt: Attempt; until?: undefined } | { attempt?: undefined; until?: Date }> {
    // Fehlt die Adresse des Besuchers, steht hier der eigene Proxy; den zu sperren träfe alle
    if (!isIP(ip) || isProxyAddress(ip)) return { attempt: none };
    const address = addressKey(ip, 4);
    const blocked = await this.until(address);
    if (blocked) return { until: blocked };
    const key = sha256(subject);
    // Immer nur ein Versuch je Adresse auf einmal, damit die Grenze genau stimmt
    const id = await tx(this.db, async (c): Promise<string | undefined> => {
      await c.query("SELECT pg_advisory_xact_lock(hashtext($1))", [address]);
      // Versuche ohne Ergebnis (Server neu gestartet) zählen nur kurz
      const r = await c.query(
        `INSERT INTO login_attempts (address, subject)
         SELECT $1, $2 WHERE (SELECT count(*) FROM login_attempts WHERE address = $1
           AND at > now() - CASE WHEN failed THEN interval '24 hours' ELSE interval '1 minute' END) < $3
         RETURNING id`, [address, key, MAX_FAILED]);
      return r.rows[0]?.id;
    });
    if (!id) return { until: await this.until(address) };
    const cancel = async () => { await this.db.query("DELETE FROM login_attempts WHERE id = $1", [id]); };
    return {
      attempt: {
        cancel,
        success: async () => {
          await this.db.query("DELETE FROM login_attempts WHERE id = $1 OR (address = $2 AND subject = $3)", [id, address, key]);
        },
        wrong: async (label) => {
          await this.db.query("UPDATE login_attempts SET failed = true WHERE id = $1", [id]);
          await this.blockIfNeeded(address, label);
        },
      },
    };
  }

  private async until(address: string): Promise<Date | undefined> {
    return (await this.db.query("SELECT until FROM blocked_addresses WHERE address = $1 AND until > now()", [address])).rows[0]?.until;
  }

  private async blockIfNeeded(address: string, reason: string) {
    await this.db.query("DELETE FROM login_attempts WHERE at < now() - interval '24 hours'");
    await this.db.query("DELETE FROM blocked_addresses WHERE until <= now()");
    const failed = (await this.db.query("SELECT count(*)::int AS n FROM login_attempts WHERE address = $1 AND failed", [address])).rows[0].n;
    if (failed < MAX_FAILED) return;
    const r = await this.db.query(
      `INSERT INTO blocked_addresses (address, reason, until) VALUES ($1, $2, now() + interval '24 hours')
       ON CONFLICT (address) DO NOTHING RETURNING address, reason, blocked_at AS "blockedAt", until`, [address, reason]);
    if (r.rows[0]) this.onBlock(r.rows[0]);
  }

  async list(): Promise<BlockedAddress[]> {
    return (await this.db.query(
      `SELECT address, reason, blocked_at AS "blockedAt", until FROM blocked_addresses WHERE until > now() ORDER BY blocked_at DESC`)).rows;
  }

  async release(address: string): Promise<boolean> {
    const r = await this.db.query("DELETE FROM blocked_addresses WHERE address = $1", [address]);
    await this.db.query("DELETE FROM login_attempts WHERE address = $1", [address]);
    this.onRelease(address);
    return !!r.rowCount;
  }
}
