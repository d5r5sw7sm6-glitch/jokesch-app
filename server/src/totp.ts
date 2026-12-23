import { createHmac, randomBytes, timingSafeEqual } from "node:crypto";

// Einmal-Codes nach RFC 6238 mit den Werten, die alle Authenticator-Apps verstehen (auch Ente Auth):
// SHA-1, 6 Ziffern, alle 30 Sekunden ein neuer Code.
const STEP_SECONDS = 30;
const ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

export function base32(data: Buffer): string {
  let bits = 0, value = 0, out = "";
  for (const byte of data) {
    value = (value << 8) | byte;
    for (bits += 8; bits >= 5; bits -= 5) out += ALPHABET[(value >>> (bits - 5)) & 31];
    value &= (1 << bits) - 1;
  }
  return bits ? out + ALPHABET[(value << (5 - bits)) & 31] : out;
}

export function fromBase32(text: string): Buffer {
  const out: number[] = [];
  let bits = 0, value = 0;
  for (const c of text) {
    value = (value << 5) | ALPHABET.indexOf(c);
    if ((bits += 5) >= 8) {
      out.push((value >>> (bits -= 8)) & 255);
      value &= (1 << bits) - 1;
    }
  }
  return Buffer.from(out);
}

export const newSecret = () => base32(randomBytes(20));

export const stepAt = (ms: number) => Math.floor(ms / 1000 / STEP_SECONDS);

export function codeAt(secret: string, step: number): string {
  const counter = Buffer.alloc(8);
  counter.writeBigUInt64BE(BigInt(step));
  const mac = createHmac("sha1", fromBase32(secret)).update(counter).digest();
  const number = mac.readUInt32BE(mac[19]! & 15) & 0x7fffffff;
  return String(number % 1_000_000).padStart(6, "0");
}

/** Zeitfenster, zu dem der Code gehört. Das vorige und das nächste zählen mit, weil Uhren leicht abweichen. */
export function matchingStep(secret: string, code: string, now = Date.now()): number | undefined {
  if (!/^\d{6}$/.test(code)) return undefined;
  const current = stepAt(now);
  return [current, current - 1, current + 1].find((s) => timingSafeEqual(Buffer.from(codeAt(secret, s)), Buffer.from(code)));
}

/** Link, mit dem eine Authenticator-App den Eintrag anlegt (auch als QR-Code lesbar) */
export function setupLink(secret: string, account: string): string {
  const issuer = "Jokesch App";
  return `otpauth://totp/${encodeURIComponent(issuer)}:${encodeURIComponent(account)}?secret=${secret}` +
    `&issuer=${encodeURIComponent(issuer)}&algorithm=SHA1&digits=6&period=${STEP_SECONDS}`;
}
