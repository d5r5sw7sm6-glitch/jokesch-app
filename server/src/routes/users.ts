import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { editsProMap, managesUsers, passwordSchema, requireRight, roles, userColumns, type AppUser, type Role } from "../auth.js";
import type { Db } from "../db.js";
import type { HiwCategory, HiwCategoryCache } from "../hiw.js";
import type { TwoFactor } from "../two-factor.js";
import { hashPassword, verifyPassword } from "../password.js";

/** Konten mit diesen Rollen ändert und vergibt nur ein Admin, sonst könnte sich ein Werkstattleiter selbst alles freischalten. */
const adminOnly = (role?: Role) => role === "admin" || role === "werkstattleiter" || role === "buchhaltung";

/** Rechte, die jemand mit Benutzerverwaltung weitergeben darf, wenn er sie selbst hat */
const ownRights = ["canSeeAllProjects", "canManageProjects", "canEditCalendar", "canManageUsers"] as const;
/** Rechte an Stunden- und Urlaubskonten vergibt und entzieht nur ein Admin, sonst ließen sich eigene Überstunden über ein Zweitkonto freigeben */
const overtimeRights = ["canViewOvertime", "canApproveOvertime", "canBookTimeOff", "canApproveLeave", "canManageLeave"] as const;

type Right = (typeof ownRights)[number] | (typeof overtimeRights)[number];
/** Diese Rechte gehen mit der Rolle an. Urlaub gehört nicht zum Werkstattleiter: Der Chef schaltet die Vertretung ausdrücklich ein. */
const roleRights: Partial<Record<Role, readonly Right[]>> = {
  werkstattleiter: [...ownRights, "canViewOvertime", "canApproveOvertime", "canBookTimeOff"],
  buchhaltung: ["canViewOvertime", "canBookTimeOff", "canManageLeave"],
};

export function userRoutes(app: FastifyInstance, db: Db, categories: HiwCategoryCache, twoFactor: TwoFactor) {
  app.get("/me", async (req) => req.user);

  app.post("/auth/logout", async (req) => {
    await db.query("DELETE FROM sessions WHERE token_hash = $1", [req.sessionHash]);
    return { ok: true };
  });

  /** Eigenes Passwort ändern; andere Sitzungen werden abgemeldet. */
  app.post("/me/password", async (req, reply) => {
    const b = z.object({ current: z.string(), new: passwordSchema }).parse(req.body);
    const row = (await db.query("SELECT password_hash FROM users WHERE id = $1", [req.user.id])).rows[0];
    if (!(await verifyPassword(b.current, row?.password_hash))) {
      return reply.code(400).send({ error: "Aktuelles Passwort ist falsch" });
    }
    await db.query("UPDATE users SET password_hash = $2 WHERE id = $1", [req.user.id, await hashPassword(b.new)]);
    await db.query("DELETE FROM sessions WHERE user_id = $1 AND token_hash <> $2", [req.user.id, req.sessionHash]);
    return { ok: true };
  });

  /** Alle Mitarbeiter, z. B. für die Auswahl von Projektmitgliedern. */
  app.get("/users", async () => {
    const r = await db.query(`SELECT ${userColumns} FROM users ORDER BY active DESC, display_name`);
    return r.rows;
  });

  const createBody = z.object({
    username: z.string().trim().min(2).max(60).regex(/^[A-Za-z0-9._-]+$/, "Nur Buchstaben, Ziffern, Punkt, Minus, Unterstrich"),
    displayName: z.string().trim().min(1).max(120),
    email: z.string().trim().email().nullish().or(z.literal("")),
    role: z.enum(roles).default("mitarbeiter"),
    password: passwordSchema,
  });

  /** Prüft, ob dieses Konto geändert (und die neue Rolle vergeben) werden darf; liefert den bisherigen Stand. */
  async function mayChange(actor: AppUser, id: string, newRole?: Role): Promise<AppUser | { status: number; error: string }> {
    const user = (await db.query<AppUser>(`SELECT ${userColumns} FROM users WHERE id = $1`, [id])).rows[0];
    if (!user) return { status: 404, error: "Mitarbeiter nicht gefunden" };
    if (actor.role !== "admin" && adminOnly(user.role)) return { status: 403, error: "Admins, Werkstattleiter und Buchhaltung kann nur ein Admin ändern" };
    if (actor.role !== "admin" && adminOnly(newRole)) return { status: 403, error: "Diese Rolle kann nur ein Admin vergeben" };
    return user;
  }

  /** Neues Konto anlegen. Werkstattleiter und Buchhaltung starten mit den Rechten ihrer Rolle. */
  app.post("/users", { preHandler: requireRight(managesUsers) }, async (req, reply) => {
    const b = createBody.parse(req.body);
    if (req.user.role !== "admin" && adminOnly(b.role)) return reply.code(403).send({ error: "Diese Rolle kann nur ein Admin vergeben" });
    const exists = await db.query("SELECT 1 FROM users WHERE lower(username) = lower($1)", [b.username]);
    if (exists.rowCount) return reply.code(409).send({ error: "Benutzername ist schon vergeben" });
    const r = await db.query(
      `INSERT INTO users (username, display_name, email, role, password_hash, can_see_all_projects, can_manage_projects,
         can_edit_calendar, can_manage_users, can_view_overtime, can_approve_overtime, can_book_time_off, can_manage_leave)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13) RETURNING ${userColumns}`,
      [b.username, b.displayName, b.email || null, b.role, await hashPassword(b.password),
        ...(["canSeeAllProjects", "canManageProjects", "canEditCalendar", "canManageUsers", "canViewOvertime", "canApproveOvertime",
          "canBookTimeOff", "canManageLeave"] as const).map((k) => roleRights[b.role]?.includes(k) ?? false)],
    );
    return reply.code(201).send(r.rows[0]);
  });

  const patch = z.object({
    role: z.enum(roles).optional(),
    active: z.boolean().optional(),
    canSeeAllProjects: z.boolean().optional(),
    canManageProjects: z.boolean().optional(),
    canEditCalendar: z.boolean().optional(),
    canManageUsers: z.boolean().optional(),
    canViewOvertime: z.boolean().optional(),
    canApproveOvertime: z.boolean().optional(),
    canBookTimeOff: z.boolean().optional(),
    canApproveLeave: z.boolean().optional(),
    canManageLeave: z.boolean().optional(),
    notifyOvertime: z.boolean().optional(),
    canEditProMap: z.boolean().optional(),
    displayName: z.string().trim().min(1).max(120).optional(),
    email: z.string().trim().email().nullish().or(z.literal("")),
    /** Farbe im HIW-Kalender (Nummer der Unterkategorie), null = keine */
    hiwKategorie: z.number().int().positive().nullable().optional(),
  });

  app.patch<{ Params: { id: string } }>("/users/:id", { preHandler: requireRight(managesUsers) }, async (req, reply) => {
    const body = patch.parse(req.body);
    const self = req.params.id.toLowerCase() === req.user.id;
    if (self && ((body.role !== undefined && body.role !== "admin") || body.active === false)) {
      return reply.code(400).send({ error: "Du kannst dir die Admin-Rechte nicht selbst entziehen" });
    }
    const allowed = await mayChange(req.user, req.params.id, body.role);
    if ("error" in allowed) return reply.code(allowed.status).send({ error: allowed.error });
    if (req.user.role !== "admin") {
      // Unveränderte Werte sind erlaubt, die App schickt manchmal alle Schalter mit
      if (overtimeRights.some((k) => body[k] !== undefined && body[k] !== allowed[k])) {
        return reply.code(403).send({ error: "Rechte für Überstunden und Urlaub kann nur ein Admin ändern" });
      }
      if (ownRights.some((k) => body[k] === true && !allowed[k] && !req.user[k])) {
        return reply.code(403).send({ error: "Du kannst nur Rechte vergeben, die du selbst hast" });
      }
    }
    // Gilt auch für Admins: Wer Mappen in ProMap ändern darf, bestimmt nur, wer es selbst darf
    if (body.canEditProMap !== undefined && body.canEditProMap !== allowed.canEditProMap && !editsProMap(req.user)) {
      return reply.code(403).send({ error: "Das Recht für ProMap kann nur vergeben, wer es selbst hat" });
    }
    // Neue Rolle: ihre Rechte gehen an. Wer Werkstattleiter oder Buchhaltung verlässt, verliert seine bisherigen Rechte. null = unverändert
    const newRole = body.role ?? allowed.role;
    const right = (k: Right) =>
      newRole === allowed.role ? null : roleRights[newRole]?.includes(k) ? true : roleRights[allowed.role] ? false : null;
    const notify = right("canApproveOvertime") === false && newRole !== "admin" ? false : null;
    let cat: HiwCategory | null = null;
    if (body.hiwKategorie) {
      cat = await categories.find(body.hiwKategorie);
      if (!cat) return reply.code(400).send({ error: "Diese HIW-Farbe gibt es nicht (mehr)" });
    }
    const r = await db.query(
      `UPDATE users SET role = COALESCE($2, role), active = COALESCE($3, active),
         display_name = COALESCE($4, display_name),
         email = CASE WHEN $5::boolean THEN NULLIF($6, '') ELSE email END,
         can_approve_overtime = COALESCE($7, can_approve_overtime),
         can_view_overtime = COALESCE($8, can_view_overtime),
         can_book_time_off = COALESCE($9, can_book_time_off),
         notify_overtime = COALESCE($10, notify_overtime),
         hiw_kategorie = CASE WHEN $11::boolean THEN $12::integer ELSE hiw_kategorie END,
         hiw_kategorie_name = CASE WHEN $11::boolean THEN $13 ELSE hiw_kategorie_name END,
         hiw_kategorie_farbe = CASE WHEN $11::boolean THEN $14 ELSE hiw_kategorie_farbe END,
         can_see_all_projects = COALESCE($15, can_see_all_projects),
         can_manage_projects = COALESCE($16, can_manage_projects),
         can_edit_calendar = COALESCE($17, can_edit_calendar),
         can_manage_users = COALESCE($18, can_manage_users),
         can_edit_promap = COALESCE($19, can_edit_promap),
         can_approve_leave = COALESCE($20, can_approve_leave),
         can_manage_leave = COALESCE($21, can_manage_leave)
       WHERE id = $1 RETURNING ${userColumns}`,
      [req.params.id, body.role ?? null, body.active ?? null, body.displayName ?? null,
        body.email !== undefined, body.email ?? null, body.canApproveOvertime ?? right("canApproveOvertime"),
        body.canViewOvertime ?? right("canViewOvertime"), body.canBookTimeOff ?? right("canBookTimeOff"), body.notifyOvertime ?? notify,
        body.hiwKategorie !== undefined, cat?.nr ?? null, cat?.name ?? null, cat?.color ?? null,
        body.canSeeAllProjects ?? right("canSeeAllProjects"), body.canManageProjects ?? right("canManageProjects"), body.canEditCalendar ?? right("canEditCalendar"), body.canManageUsers ?? right("canManageUsers"),
        body.canEditProMap ?? null, body.canApproveLeave ?? right("canApproveLeave"), body.canManageLeave ?? right("canManageLeave")],
    );
    if (!r.rowCount) return reply.code(404).send({ error: "Mitarbeiter nicht gefunden" });
    // Der eigene Eintrag gehört zur Admin-Rolle; wer sie später wieder bekommt, richtet ihn neu ein
    if (allowed.role === "admin" && newRole !== "admin") await twoFactor.reset(req.params.id);
    if (body.active === false) await db.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
    return r.rows[0];
  });

  /** Passwort eines Mitarbeiters neu setzen; bestehende Anmeldungen enden. */
  app.post<{ Params: { id: string } }>("/users/:id/password", { preHandler: requireRight(managesUsers) }, async (req, reply) => {
    const b = z.object({ password: passwordSchema }).parse(req.body);
    const allowed = await mayChange(req.user, req.params.id);
    if ("error" in allowed) return reply.code(allowed.status).send({ error: allowed.error });
    // Mit einem neuen Passwort könnte man sich als dieser Mitarbeiter anmelden und dessen Rechte benutzen
    if (req.user.role !== "admin" && (overtimeRights.some((k) => allowed[k]) || ownRights.some((k) => allowed[k] && !req.user[k]))) {
      return reply.code(403).send({ error: "Dieser Mitarbeiter hat besondere Rechte. Sein Passwort kann nur ein Admin neu setzen." });
    }
    if (allowed.canEditProMap && !editsProMap(req.user)) {
      return reply.code(403).send({ error: "Dieses Konto darf Mappen in ProMap ändern. Sein Passwort kann nur neu setzen, wer das auch darf." });
    }
    const r = await db.query("UPDATE users SET password_hash = $2 WHERE id = $1", [req.params.id, await hashPassword(b.password)]);
    if (!r.rowCount) return reply.code(404).send({ error: "Mitarbeiter nicht gefunden" });
    await db.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
    return { ok: true };
  });
}
