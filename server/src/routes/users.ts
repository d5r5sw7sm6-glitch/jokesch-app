import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { requireRole, userColumns } from "../auth.js";
import type { Db } from "../db.js";

export function userRoutes(app: FastifyInstance, db: Db) {
  app.get("/me", async (req) => req.user);

  /** Alle Mitarbeiter, z. B. für die Auswahl von Projektmitgliedern. */
  app.get("/users", async () => {
    const r = await db.query(`SELECT ${userColumns} FROM users ORDER BY active DESC, display_name`);
    return r.rows;
  });

  const patch = z.object({
    role: z.enum(["admin", "projektleiter", "mitarbeiter"]).optional(),
    active: z.boolean().optional(),
  });

  app.patch<{ Params: { id: string } }>("/users/:id", { preHandler: requireRole("admin") }, async (req, reply) => {
    const body = patch.parse(req.body);
    if (req.params.id === req.user.id && (body.role !== undefined && body.role !== "admin" || body.active === false)) {
      return reply.code(400).send({ error: "Du kannst dir die Admin-Rechte nicht selbst entziehen" });
    }
    const r = await db.query(
      `UPDATE users SET role = COALESCE($2, role), active = COALESCE($3, active)
       WHERE id = $1 RETURNING ${userColumns}`,
      [req.params.id, body.role ?? null, body.active ?? null],
    );
    if (!r.rowCount) return reply.code(404).send({ error: "Mitarbeiter nicht gefunden" });
    return r.rows[0];
  });
}
