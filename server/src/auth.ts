import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import type { Db } from "./db.js";
import { hashPassword, MIN_PASSWORD_LENGTH, newToken, sha256, verifyPassword } from "./password.js";
import { LoginThrottle } from "./throttle.js";

export const roles = ["admin", "werkstattleiter", "projektleiter", "mitarbeiter"] as const;
export type Role = (typeof roles)[number];

export interface AppUser {
  id: string;
  username: string;
  displayName: string;
  email: string | null;
  role: Role;
  active: boolean;
  // Funktionen eines Werkstattleiters; bei anderen Rollen ohne Wirkung (siehe seesAllProjects usw.)
  canSeeAllProjects: boolean;
  canManageProjects: boolean;
  canEditCalendar: boolean;
  canManageUsers: boolean;
  // Rechte für Überstunden und Freizeit; Admins dürfen immer alles
  canViewOvertime: boolean;
  canApproveOvertime: boolean;
  canBookTimeOff: boolean;
  /** E-Mail bei neuen Anträgen */
  notifyOvertime: boolean;
  /** Farbe im HIW-Kalender: Nummer, Name und Farbe der HIW-Unterkategorie (null = keine) */
  hiwKategorie: number | null;
  hiwKategorieName: string | null;
  hiwKategorieFarbe: string | null;
}

declare module "fastify" {
  interface FastifyRequest {
    user: AppUser;
    sessionHash: string;
  }
}

export const userColumns = `id, username, display_name AS "displayName", email, role, active, can_see_all_projects AS "canSeeAllProjects", can_manage_projects AS "canManageProjects", can_edit_calendar AS "canEditCalendar", can_manage_users AS "canManageUsers", can_view_overtime AS "canViewOvertime", can_approve_overtime AS "canApproveOvertime", can_book_time_off AS "canBookTimeOff", notify_overtime AS "notifyOvertime", hiw_kategorie AS "hiwKategorie", hiw_kategorie_name AS "hiwKategorieName", hiw_kategorie_farbe AS "hiwKategorieFarbe"`;

/** Abgemeldet wird nur, wer die App so viele Tage am Stück nicht benutzt; jede Nutzung verlängert die Sitzung. */
const SESSION_DAYS = 90;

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

export type LoginResult = { ok: true; token: string; user: AppUser } | { ok: false; status: number; error: string };
export type Login = (username: string, password: string, ip: string) => Promise<LoginResult>;

/** Länger ist kein Benutzername und kein Passwort (siehe passwordSchema); Anfragen an die Anmeldung bleiben klein. */
const MAX_LENGTH = 200;
export const LOGIN_BODY_LIMIT = 10 * 1024;

/** Anmeldung mit Bremse gegen Passwort-Raten; App und Freigabeseite teilen sich dieselbe Zählung. */
export function createLogin(db: Db): Login {
  const throttle = new LoginThrottle();
  // Bei unbekannten Namen wird genauso lange gerechnet, sonst verrät die Antwortzeit, welche Konten es gibt
  const unknownUser = hashPassword(newToken());
  return async (username, password, ip) => {
    const wrong = { ok: false, status: 401, error: "Benutzername oder Passwort falsch" } as const;
    if (username.length > MAX_LENGTH || password.length > MAX_LENGTH) return wrong;
    // Bremse und Datenbank müssen denselben Namen meinen, deshalb nur einmal hier in Kleinbuchstaben
    const name = username.toLowerCase();
    const success = throttle.take(name, ip);
    if (!success) {
      return { ok: false, status: 429, error: "Zu viele Fehlversuche. Bitte in 15 Minuten erneut versuchen." };
    }
    const r = await db.query(`SELECT ${userColumns}, password_hash FROM users WHERE lower(username) = $1`, [name]);
    const row = r.rows[0];
    const matches = await verifyPassword(password, row ? row.password_hash : await unknownUser);
    if (!row || !matches) return wrong;
    success();
    if (!row.active) return { ok: false, status: 403, error: "Konto ist deaktiviert" };
    const { password_hash: _, ...user } = row;
    return { ok: true, token: await createSession(db, user.id), user };
  };
}

/** Öffentliche Anmelde-Routen: POST /auth/login */
export function authRoutes(app: FastifyInstance, login: Login) {
  const body = z.object({ username: z.string().trim().min(1), password: z.string().min(1) });

  app.post("/auth/login", { bodyLimit: LOGIN_BODY_LIMIT }, async (req, reply) => {
    const b = body.parse(req.body);
    const r = await login(b.username, b.password, req.ip);
    if (!r.ok) return reply.code(r.status).send({ error: r.error });
    return { token: r.token, user: r.user };
  });
}

/** Benutzer zu einem gültigen Sitzungs-Token; verlängert die Sitzung (höchstens einmal am Tag wird geschrieben) */
export async function userForToken(db: Db, token: string): Promise<AppUser | undefined> {
  const hash = sha256(token);
  const r = await db.query(
    `SELECT ${userColumns.split(", ").map((c) => `u.${c.trim()}`).join(", ")}
     FROM sessions s JOIN users u ON u.id = s.user_id
     WHERE s.token_hash = $1 AND s.expires_at > now()`,
    [hash],
  );
  if (r.rows[0]) {
    await db.query(
      `UPDATE sessions SET expires_at = now() + make_interval(days => $2)
       WHERE token_hash = $1 AND expires_at < now() + make_interval(days => $2 - 1)`,
      [hash, SESSION_DAYS],
    );
  }
  return r.rows[0];
}

/** Prüft das Sitzungs-Token (Bearer) für alle geschützten Routen. */
export function createAuth(db: Db) {
  return async function authenticate(req: FastifyRequest, reply: FastifyReply) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
    if (!token) return reply.code(401).send({ error: "Nicht angemeldet" });
    const user = await userForToken(db, token);
    if (!user) return reply.code(401).send({ error: "Anmeldung abgelaufen" });
    if (!user.active) return reply.code(403).send({ error: "Konto ist deaktiviert" });
    req.user = user;
    req.sessionHash = sha256(token);
  };
}

// Was darf wer? Admins alles, Werkstattleiter die für sie eingeschalteten Funktionen.
const isLead = (u: AppUser) => u.role === "werkstattleiter";
/** Alle Projekte samt Chats und Dateien sehen, auch ohne Mitglied zu sein */
export const seesAllProjects = (u: AppUser) => u.role === "admin" || (isLead(u) && u.canSeeAllProjects);
/** Mitglieder eines Projekts festlegen */
export const managesMembers = (u: AppUser) => u.role === "admin" || (isLead(u) && u.canManageProjects);
/** Kunden und Projekte anlegen und ändern, Dateien löschen, Kunden-Links */
export const managesProjects = (u: AppUser) => managesMembers(u) || u.role === "projektleiter";
/** Alle Termine ändern und löschen, nicht nur die selbst angelegten */
export const editsCalendar = (u: AppUser) => u.role === "admin" || u.role === "projektleiter" || (isLead(u) && u.canEditCalendar);
/** Konten anlegen, ändern und sperren */
export const managesUsers = (u: AppUser) => u.role === "admin" || (isLead(u) && u.canManageUsers);

export function requireRight(allowed: (u: AppUser) => boolean) {
  return async (req: FastifyRequest, reply: FastifyReply) => {
    if (!allowed(req.user)) return reply.code(403).send({ error: "Keine Berechtigung" });
  };
}

export const passwordSchema = z.string().min(MIN_PASSWORD_LENGTH, `Mindestens ${MIN_PASSWORD_LENGTH} Zeichen`).max(200);
