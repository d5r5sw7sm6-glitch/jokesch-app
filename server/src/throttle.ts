import { BlockList, isIPv6 } from "node:net";

/**
 * Nur Caddy darf die Adresse des Besuchers mitteilen (X-Forwarded-For). Caddy läuft auf derselben Maschine und kommt
 * über das Docker-Netz an; Geräte im Büronetz, die Port 8090 direkt aufrufen, könnten sonst eine falsche Adresse angeben.
 */
export const TRUSTED_PROXIES = ["loopback", "172.16.0.0/12"];
const proxies = new BlockList();
proxies.addSubnet("127.0.0.0", 8, "ipv4");
proxies.addAddress("::1", "ipv6");
proxies.addSubnet("172.16.0.0", 12, "ipv4");
const bare = (ip: string) => ip.replace(/^::ffff:(?=\d+\.)/i, "");
export const isProxyAddress = (ip: string) => proxies.check(bare(ip), isIPv6(bare(ip)) ? "ipv6" : "ipv4");

const WINDOW_MS = 15 * 60_000;
/** Fehlversuche je Zeitfenster: eine Adresse bei einem Konto, eine Adresse insgesamt, ein Konto über alle Adressen */
const LIMITS = { pair: 10, ip: 50, user: 200 };
const MAX_ENTRIES = 20_000;

/** IPv6-Anschlüsse bekommen ganze Netze, deshalb zählt dort nur der Anfang der Adresse (3 Gruppen = /48, 4 = /64). */
export function addressKey(ip: string, groupCount = 3): string {
  const v4 = bare(ip);
  if (!isIPv6(v4)) return v4;
  const [head = "", tail] = v4.toLowerCase().split("::");
  const left = head ? head.split(":") : [];
  const right = tail ? tail.split(":") : [];
  const groups = tail === undefined ? left : [...left, ...Array(Math.max(0, 8 - left.length - right.length)).fill("0"), ...right];
  return groups.slice(0, groupCount).map((g) => g.replace(/^0+(?=.)/, "")).join(":");
}

/** Nach dem Passwort dürfen je Konto nur wenige Codes probiert werden, egal von welcher Adresse */
const CODE_LIMIT = 10;

/**
 * Bremse gegen Passwort-Raten. Ein Versuch wird gezählt, BEVOR das Passwort geprüft wird, damit auch viele
 * gleichzeitige Versuche an die Grenze stoßen. Gezählt wird je Adresse, damit Fremde kein Konto aussperren können.
 */
export class LoginThrottle {
  private entries = new Map<string, { count: number; until: number }>();

  /**
   * Zählt den Versuch; undefined = zu viele Fehlversuche. Nach vollständiger Anmeldung `success` aufrufen;
   * `cancel` nimmt nur diesen Versuch zurück (Passwort richtig, Code fehlt noch).
   */
  take(username: string, ip: string): { success: () => void; cancel: () => void } | undefined {
    const now = Date.now();
    const address = addressKey(ip);
    const pair = `p ${address} ${username}`;
    const keys: [string, number][] = [[pair, LIMITS.pair], [`i ${address}`, LIMITS.ip], [`u ${username}`, LIMITS.user]];
    if (keys.some(([key, limit]) => this.count(key, now) >= limit)) return undefined;
    if (this.entries.size + keys.length > MAX_ENTRIES) this.prune(now);
    for (const [key] of keys) this.add(key, now);
    return {
      success: () => {
        this.entries.delete(pair);
        for (const [key] of keys.slice(1)) this.undo(key);
      },
      cancel: () => { for (const [key] of keys) this.undo(key); },
    };
  }

  /** Zählt einen Code-Versuch zu einem Konto, dessen Passwort schon stimmte; false = zu viele */
  takeCode(userId: string): boolean {
    const now = Date.now();
    const key = `c ${userId}`;
    if (this.count(key, now) >= CODE_LIMIT) return false;
    this.add(key, now);
    return true;
  }

  codeAccepted(userId: string) {
    this.entries.delete(`c ${userId}`);
  }

  /** Eine Sperre wurde aufgehoben: Auch die kurze Bremse dieser Adresse beginnt von vorn. */
  forget(address: string) {
    for (const key of this.entries.keys()) {
      const [kind, network = ""] = key.split(" ");
      if ((kind === "p" || kind === "i") && (network === address || address.startsWith(`${network}:`))) this.entries.delete(key);
    }
  }

  private add(key: string, now: number) {
    if (this.count(key, now)) this.entries.get(key)!.count++;
    else this.entries.set(key, { count: 1, until: now + WINDOW_MS });
  }

  private undo(key: string) {
    const e = this.entries.get(key);
    if (e && --e.count <= 0) this.entries.delete(key);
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

/** Bremse für öffentliche Routen: höchstens so viele Anfragen je Stunde von einer Adresse und insgesamt; false = zu viele */
export function hourlyLimit(perAddress: number, total: number) {
  const recent = new Map<string, number[]>();
  return (ip: string): boolean => {
    const now = Date.now();
    let sum = 0;
    for (const [key, times] of recent) {
      const left = times.filter((t) => now - t < 60 * 60_000);
      if (left.length) recent.set(key, left);
      else recent.delete(key);
      sum += left.length;
    }
    const key = addressKey(ip, 4);
    const own = recent.get(key) ?? [];
    if (own.length >= perAddress || sum >= total) return false;
    recent.set(key, [...own, now]);
    return true;
  };
}

/** Höchstens so viele gelungene Vorgänge je Adresse in 24 Stunden; null = zu viele. Ging es schief, zählt `undo` ihn nicht mit. */
export function dailyLimit(perAddress: number) {
  const recent = new Map<string, { at: number }[]>();
  return (ip: string): { undo: () => void } | null => {
    const now = Date.now();
    for (const [key, list] of recent) {
      const left = list.filter((x) => now - x.at < 24 * 60 * 60_000);
      if (left.length) recent.set(key, left);
      else recent.delete(key);
    }
    const key = addressKey(ip, 4);
    const own = recent.get(key) ?? [];
    if (own.length >= perAddress) return null;
    const entry = { at: now };
    recent.set(key, [...own, entry]);
    return { undo: () => { recent.set(key, (recent.get(key) ?? []).filter((x) => x !== entry)); } };
  };
}
