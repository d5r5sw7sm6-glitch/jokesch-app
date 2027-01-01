import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { editsProMap, hasPowers, managesUsers, passwordSchema, powersOf, requireRight, roles, userColumns, type AppUser, type Role } from "../auth.js";
import { tx, type Db } from "../db.js";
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

export class UserError extends Error {
  constructor(readonly status: number, message: string) {
    super(message);
  }
}

const ONLY_OWN = "Du kannst nur Rechte vergeben, die du selbst hast";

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
    const hash = await hashPassword(b.new);
    const changed = await tx(db, async (c) => {
      // Nur wenn noch das eben geprüfte Passwort gilt
      const r = await c.query("UPDATE users SET password_hash = $2, password_set_by = id WHERE id = $1 AND password_hash = $3",
        [req.user.id, hash, row.password_hash]);
      if (r.rowCount) await c.query("DELETE FROM sessions WHERE user_id = $1 AND token_hash <> $2", [req.user.id, req.sessionHash]);
      return !!r.rowCount;
    });
    if (!changed) return reply.code(409).send({ error: "Das Passwort wurde gerade an anderer Stelle geändert. Bitte neu anmelden." });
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

  type Changing = AppUser & { passwordSetBy: string | null };

  /** Sperrt das Konto bis zum Ende der Transaktion und prüft, ob es geändert (und die neue Rolle vergeben) werden darf; liefert den bisherigen Stand. */
  async function mayChange(c: Pick<Db, "query">, actor: AppUser, id: string, newRole?: Role): Promise<Changing> {
    const user = (await c.query<Changing>(`SELECT ${userColumns}, password_set_by AS "passwordSetBy" FROM users WHERE id = $1 FOR NO KEY UPDATE`, [id])).rows[0];
    if (!user) throw new UserError(404, "Mitarbeiter nicht gefunden");
    if (actor.role !== "admin" && adminOnly(user.role)) throw new UserError(403, "Admins, Werkstattleiter und Buchhaltung kann nur ein Admin ändern");
    if (actor.role !== "admin" && adminOnly(newRole)) throw new UserError(403, "Diese Rolle kann nur ein Admin vergeben");
    return user;
  }

  /** Wer das Passwort eines Kontos kennt, könnte dessen neue Rechte benutzen: Er muss sie selbst haben. */
  async function checkPasswordSetter(c: Pick<Db, "query">, user: Changing, gained: string[]) {
    if (!user.passwordSetBy) {
      // Nicht bekannt, wer das Passwort gesetzt hat: wenigstens alle bisherigen Anmeldungen beenden
      await c.query("DELETE FROM sessions WHERE user_id = $1", [user.id]);
      return;
    }
    if (user.passwordSetBy === user.id) return;
    const setter = (await c.query<AppUser>(`SELECT ${userColumns} FROM users WHERE id = $1`, [user.passwordSetBy])).rows[0];
    if (setter?.active && hasPowers(setter, gained)) return;
    throw new UserError(409, `Das Passwort dieses Kontos hat zuletzt ${setter?.displayName ?? "jemand anderes"} gesetzt. Bitte zuerst ein neues Passwort setzen oder den Mitarbeiter sein Passwort selbst ändern lassen, danach die Rechte vergeben.`);
  }

  /** Neues Konto anlegen. Werkstattleiter und Buchhaltung starten mit den Rechten ihrer Rolle. */
  app.post("/users", { preHandler: requireRight(managesUsers) }, async (req, reply) => {
    const b = createBody.parse(req.body);
    if (req.user.role !== "admin" && adminOnly(b.role)) return reply.code(403).send({ error: "Diese Rolle kann nur ein Admin vergeben" });
    const exists = await db.query("SELECT 1 FROM users WHERE lower(username) = lower($1)", [b.username]);
    if (exists.rowCount) return reply.code(409).send({ error: "Benutzername ist schon vergeben" });
    const hash = await hashPassword(b.password);
    const user = await tx(db, async (c) => {
      const r = await c.query<AppUser>(
        `INSERT INTO users (username, display_name, email, role, password_hash, can_see_all_projects, can_manage_projects,
           can_edit_calendar, can_manage_users, can_view_overtime, can_approve_overtime, can_book_time_off, can_manage_leave, password_set_by)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14) RETURNING ${userColumns}`,
        [b.username, b.displayName, b.email || null, b.role, hash,
          ...(["canSeeAllProjects", "canManageProjects", "canEditCalendar", "canManageUsers", "canViewOvertime", "canApproveOvertime",
            "canBookTimeOff", "canManageLeave"] as const).map((k) => roleRights[b.role]?.includes(k) ?? false), req.user.id],
      );
      // Auch eine Rolle (Projektleiter) bringt Rechte mit
      if (req.user.role !== "admin" && !hasPowers(req.user, powersOf(r.rows[0]!))) throw new UserError(403, ONLY_OWN);
      return r.rows[0];
    });
    return reply.code(201).send(user);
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
    let cat: HiwCategory | null = null;
    if (body.hiwKategorie) {
      cat = await categories.find(body.hiwKategorie);
      if (!cat) return reply.code(400).send({ error: "Diese HIW-Farbe gibt es nicht (mehr)" });
    }
    const { user, leftAdmin } = await tx(db, async (c) => {
      const allowed = await mayChange(c, req.user, req.params.id, body.role);
      if (req.user.role !== "admin") {
        // Unveränderte Werte sind erlaubt, die App schickt manchmal alle Schalter mit
        if (overtimeRights.some((k) => body[k] !== undefined && body[k] !== allowed[k])) {
          throw new UserError(403, "Rechte für Überstunden und Urlaub kann nur ein Admin ändern");
        }
        if (ownRights.some((k) => body[k] === true && !allowed[k] && !req.user[k])) {
          throw new UserError(403, ONLY_OWN);
        }
      }
      // Gilt auch für Admins: Wer Mappen in ProMap ändern darf, bestimmt nur, wer es selbst darf
      if (body.canEditProMap !== undefined && body.canEditProMap !== allowed.canEditProMap && !editsProMap(req.user)) {
        throw new UserError(403, "Das Recht für ProMap kann nur vergeben, wer es selbst hat");
      }
      // Neue Rolle: ihre Rechte gehen an. Wer Werkstattleiter oder Buchhaltung verlässt, verliert seine bisherigen Rechte. null = unverändert
      const newRole = body.role ?? allowed.role;
      const right = (k: Right) =>
        newRole === allowed.role ? null : roleRights[newRole]?.includes(k) ? true : roleRights[allowed.role] ? false : null;
      const notify = right("canApproveOvertime") === false && newRole !== "admin" ? false : null;
      const r = await c.query<AppUser>(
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
      const changed = r.rows[0]!;
      const gained = powersOf(changed).filter((p) => !hasPowers(allowed, [p]));
      if (gained.length) {
        // Auch eine Rolle (Projektleiter) bringt Rechte mit
        if (req.user.role !== "admin" && !hasPowers(req.user, gained)) throw new UserError(403, ONLY_OWN);
        await checkPasswordSetter(c, allowed, gained);
      }
      if (body.active === false) await c.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
      return { user: changed, leftAdmin: allowed.role === "admin" && newRole !== "admin" };
    });
    // Der eigene Eintrag gehört zur Admin-Rolle; wer sie später wieder bekommt, richtet ihn neu ein
    if (leftAdmin) await twoFactor.reset(req.params.id);
    return user;
  });

  /** Passwort eines Mitarbeiters neu setzen; bestehende Anmeldungen enden. */
  app.post<{ Params: { id: string } }>("/users/:id/password", { preHandler: requireRight(managesUsers) }, async (req) => {
    const b = z.object({ password: passwordSchema }).parse(req.body);
    const hash = await hashPassword(b.password);
    await tx(db, async (c) => {
      const allowed = await mayChange(c, req.user, req.params.id);
      // Mit einem neuen Passwort könnte man sich als dieser Mitarbeiter anmelden und dessen Rechte benutzen
      if (allowed.canEditProMap && !editsProMap(req.user)) {
        throw new UserError(403, "Dieses Konto darf Mappen in ProMap ändern. Sein Passwort kann nur neu setzen, wer das auch darf.");
      }
      if (req.user.role !== "admin" && (overtimeRights.some((k) => allowed[k]) || ownRights.some((k) => allowed[k] && !req.user[k])
        || !hasPowers(req.user, powersOf(allowed)))) {
        throw new UserError(403, "Dieser Mitarbeiter hat besondere Rechte. Sein Passwort kann nur ein Admin neu setzen.");
      }
      await c.query("UPDATE users SET password_hash = $2, password_set_by = $3 WHERE id = $1", [req.params.id, hash, req.user.id]);
      await c.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
    });
    return { ok: true };
  });
}
