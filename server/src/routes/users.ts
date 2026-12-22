import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { passwordSchema, requireRole, userColumns } from "../auth.js";
import type { Db } from "../db.js";
import type { HiwCategory, HiwCategoryCache } from "../hiw.js";
import { hashPassword, verifyPassword } from "../password.js";

const roles = ["admin", "projektleiter", "mitarbeiter"] as const;

export function userRoutes(app: FastifyInstance, db: Db, categories: HiwCategoryCache) {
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

  /** Neues Konto anlegen: nur Admins. */
  app.post("/users", { preHandler: requireRole("admin") }, async (req, reply) => {
    const b = createBody.parse(req.body);
    const exists = await db.query("SELECT 1 FROM users WHERE lower(username) = lower($1)", [b.username]);
    if (exists.rowCount) return reply.code(409).send({ error: "Benutzername ist schon vergeben" });
    const r = await db.query(
      `INSERT INTO users (username, display_name, email, role, password_hash)
       VALUES ($1, $2, $3, $4, $5) RETURNING ${userColumns}`,
      [b.username, b.displayName, b.email || null, b.role, await hashPassword(b.password)],
    );
    return reply.code(201).send(r.rows[0]);
  });

  const patch = z.object({
    role: z.enum(roles).optional(),
    active: z.boolean().optional(),
    canViewOvertime: z.boolean().optional(),
    canApproveOvertime: z.boolean().optional(),
    canBookTimeOff: z.boolean().optional(),
    notifyOvertime: z.boolean().optional(),
    displayName: z.string().trim().min(1).max(120).optional(),
    email: z.string().trim().email().nullish().or(z.literal("")),
    /** Farbe im HIW-Kalender (Nummer der Unterkategorie), null = keine */
    hiwKategorie: z.number().int().positive().nullable().optional(),
  });

  app.patch<{ Params: { id: string } }>("/users/:id", { preHandler: requireRole("admin") }, async (req, reply) => {
    const body = patch.parse(req.body);
    if (req.params.id === req.user.id && ((body.role !== undefined && body.role !== "admin") || body.active === false)) {
      return reply.code(400).send({ error: "Du kannst dir die Admin-Rechte nicht selbst entziehen" });
    }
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
         hiw_kategorie_farbe = CASE WHEN $11::boolean THEN $14 ELSE hiw_kategorie_farbe END
       WHERE id = $1 RETURNING ${userColumns}`,
      [req.params.id, body.role ?? null, body.active ?? null, body.displayName ?? null,
        body.email !== undefined, body.email ?? null, body.canApproveOvertime ?? null,
        body.canViewOvertime ?? null, body.canBookTimeOff ?? null, body.notifyOvertime ?? null,
        body.hiwKategorie !== undefined, cat?.nr ?? null, cat?.name ?? null, cat?.color ?? null],
    );
    if (!r.rowCount) return reply.code(404).send({ error: "Mitarbeiter nicht gefunden" });
    if (body.active === false) await db.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
    return r.rows[0];
  });

  /** Passwort eines Mitarbeiters neu setzen (Admin); bestehende Anmeldungen enden. */
  app.post<{ Params: { id: string } }>("/users/:id/password", { preHandler: requireRole("admin") }, async (req, reply) => {
    const b = z.object({ password: passwordSchema }).parse(req.body);
    const r = await db.query("UPDATE users SET password_hash = $2 WHERE id = $1", [req.params.id, await hashPassword(b.password)]);
    if (!r.rowCount) return reply.code(404).send({ error: "Mitarbeiter nicht gefunden" });
    await db.query("DELETE FROM sessions WHERE user_id = $1", [req.params.id]);
    return { ok: true };
  });
}
