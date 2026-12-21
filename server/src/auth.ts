import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import type { Db } from "./db.js";
import { hashPassword, MIN_PASSWORD_LENGTH, newToken, sha256, verifyPassword } from "./password.js";

export type Role = "admin" | "projektleiter" | "mitarbeiter";

export interface AppUser {
  id: string;
  username: string;
  displayName: string;
  email: string | null;
  role: Role;
  active: boolean;
  /** Darf Überstunden anderer Mitarbeiter freigeben (Admins dürfen es immer) */
  canApproveOvertime: boolean;
}

declare module "fastify" {
  interface FastifyRequest {
    user: AppUser;
    sessionHash: string;
  }
}

export const userColumns = `id, username, display_name AS "displayName", email, role, active, can_approve_overtime AS "canApproveOvertime"`;

const SESSION_DAYS = 90;

/** Einfache Bremse gegen Passwort-Raten: max. 10 Fehlversuche je Benutzername in 15 Minuten. */
class LoginThrottle {
  private fails = new Map<string, { count: number; until: number }>();
  blocked(key: string) {
    const f = this.fails.get(key);
    return !!f && f.until > Date.now() && f.count >= 10;
  }
  fail(key: string) {
    const now = Date.now();
    const f = this.fails.get(key);
    const entry = f && f.until > now ? f : { count: 0, until: now + 15 * 60 * 1000 };
    entry.count++;
    this.fails.set(key, entry);
  }
  reset(key: string) {
    this.fails.delete(key);
  }
}

export async function createSession(db: Db, userId: string): Promise<string> {
  const token = newToken();
  await db.query(
    `INSERT INTO sessions (token_hash, user_id, expires_at) VALUES ($1, $2, now() + make_interval(days => $3))`,
    [sha256(token), userId, SESSION_DAYS],
  );
  return token;
}

/** Legt beim Start den ersten Admin an, falls es ihn noch nicht gibt. */
export async function ensureAdmin(db: Db, username?: string, password?: string) {
  if (!username || !password) return false;
  const exists = await db.query("SELECT 1 FROM users WHERE lower(username) = lower($1)", [username]);
  if (exists.rowCount) return false;
  await db.query(
    `INSERT INTO users (username, display_name, role, password_hash) VALUES ($1, $1, 'admin', $2)`,
    [username, await hashPassword(password)],
  );
  return true;
}

/** Öffentliche Anmelde-Routen: POST /auth/login */
export function authRoutes(app: FastifyInstance, db: Db) {
  const throttle = new LoginThrottle();
  const body = z.object({ username: z.string().trim().min(1), password: z.string().min(1) });

  app.post("/auth/login", async (req, reply) => {
    const b = body.parse(req.body);
    const key = b.username.toLowerCase();
    if (throttle.blocked(key)) {
      return reply.code(429).send({ error: "Zu viele Fehlversuche. Bitte in 15 Minuten erneut versuchen." });
    }
    const r = await db.query(`SELECT ${userColumns}, password_hash FROM users WHERE lower(username) = lower($1)`, [b.username]);
    const row = r.rows[0];
    if (!row || !(await verifyPassword(b.password, row.password_hash))) {
      throttle.fail(key);
      return reply.code(401).send({ error: "Benutzername oder Passwort falsch" });
    }
    if (!row.active) return reply.code(403).send({ error: "Konto ist deaktiviert" });
    throttle.reset(key);
    const { password_hash: _, ...user } = row;
    return { token: await createSession(db, user.id), user };
  });
}

/** Prüft das Sitzungs-Token (Bearer) für alle geschützten Routen. */
export function createAuth(db: Db) {
  return async function authenticate(req: FastifyRequest, reply: FastifyReply) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
    if (!token) return reply.code(401).send({ error: "Nicht angemeldet" });
    const hash = sha256(token);
    const r = await db.query(
      `SELECT ${userColumns.split(", ").map((c) => `u.${c}`).join(", ")}
       FROM sessions s JOIN users u ON u.id = s.user_id
       WHERE s.token_hash = $1 AND s.expires_at > now()`,
      [hash],
    );
    const user = r.rows[0] as AppUser | undefined;
    if (!user) return reply.code(401).send({ error: "Anmeldung abgelaufen" });
    if (!user.active) return reply.code(403).send({ error: "Konto ist deaktiviert" });
    req.user = user;
    req.sessionHash = hash;
  };
}

export function requireRole(...roles: Role[]) {
  return async (req: FastifyRequest, reply: FastifyReply) => {
    if (!roles.includes(req.user.role)) return reply.code(403).send({ error: "Keine Berechtigung" });
  };
}

export const passwordSchema = z.string().min(MIN_PASSWORD_LENGTH, `Mindestens ${MIN_PASSWORD_LENGTH} Zeichen`).max(200);
