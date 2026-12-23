import { isIPv6 } from "node:net";

const WINDOW_MS = 15 * 60_000;
/** Fehlversuche je Zeitfenster: eine Adresse bei einem Konto, eine Adresse insgesamt, ein Konto über alle Adressen */
const LIMITS = { pair: 10, ip: 50, user: 200 };
const MAX_ENTRIES = 20_000;

/** IPv6-Anschlüsse bekommen ganze Netze, deshalb zählt dort nur der Anfang der Adresse (/48). */
export function addressKey(ip: string): string {
  const v4 = ip.replace(/^::ffff:(?=\d+\.)/i, "");
  if (!isIPv6(v4)) return v4;
  const [head = "", tail] = v4.toLowerCase().split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return groups.slice(0, 3).map((g) => g.replace(/^0+(?=.)/, "")).join(":");
}

/**
 * Bremse gegen Passwort-Raten. Ein Versuch wird gezählt, BEVOR das Passwort geprüft wird, damit auch viele
 * gleichzeitige Versuche an die Grenze stoßen. Gezählt wird je Adresse, damit Fremde kein Konto aussperren können.
 */
export class LoginThrottle {
  private entries = new Map<string, { count: number; until: number }>();

  /** Zählt den Versuch; undefined = zu viele Fehlversuche. Nach richtigem Passwort die zurückgegebene Funktion aufrufen. */
  take(username: string, ip: string): (() => void) | undefined {
    const now = Date.now();
    const address = addressKey(ip);
    const pair = `p ${address} ${username}`;
    const keys: [string, number][] = [[pair, LIMITS.pair], [`i ${address}`, LIMITS.ip], [`u ${username}`, LIMITS.user]];
    if (keys.some(([key, limit]) => this.count(key, now) >= limit)) return undefined;
    if (this.entries.size + keys.length > MAX_ENTRIES) this.prune(now);
    for (const [key] of keys) {
      const count = this.count(key, now);
      if (count) this.entries.get(key)!.count++;
      else this.entries.set(key, { count: 1, until: now + WINDOW_MS });
    }
    return () => {
      this.entries.delete(pair);
      for (const [key] of keys.slice(1)) {
        const e = this.entries.get(key);
        if (e && --e.count <= 0) this.entries.delete(key);
      }
    };
  }

  get size() {
    return this.entries.size;
  }

  private count(key: string, now: number) {
    const e = this.entries.get(key);
    return e && e.until > now ? e.count : 0;
  }

  /** Abgelaufenes entfernen; reicht das nicht, die ältesten Einträge. */
  private prune(now: number) {
    for (const [key, e] of this.entries) if (e.until <= now) this.entries.delete(key);
    for (const key of this.entries.keys()) {
      if (this.entries.size <= MAX_ENTRIES * 0.9) break;
      this.entries.delete(key);
    }
  }
}
