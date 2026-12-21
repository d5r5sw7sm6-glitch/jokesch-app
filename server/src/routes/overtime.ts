import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import type { AppUser } from "../auth.js";
import type { Db } from "../db.js";
import { berlinDay, overtimeWorkbook, type OvertimeRow } from "../overtime-excel.js";

const canApprove = (u: AppUser) => u.role === "admin" || u.canApproveOvertime;

const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Ungültiges Datum")
  .refine((s) => {
    const d = new Date(`${s}T00:00:00Z`);
    return !Number.isNaN(d.getTime()) && d.toISOString().startsWith(s);
  }, "Ungültiges Datum");

const text = (max: number) => z.string().trim().max(max, `Höchstens ${max} Zeichen`).nullish().transform((s) => s || null);

const entryBody = z.object({
  date: day.refine((s) => s <= berlinDay(new Date()), "Das Datum liegt in der Zukunft"),
  minutes: z.number().int().min(1, "Bitte eine Dauer angeben").max(1440, "Höchstens 24 Stunden je Eintrag"),
  customerName: text(200),
  hiwKundnr: z.number().int().positive().max(2_147_483_647).nullish(),
  note: text(1000),
});

const rangeQuery = z.object({ from: day.optional(), to: day.optional() });

const select = `SELECT o.id, o.user_id AS "userId", u.display_name AS "userName",
  to_char(o.work_date, 'YYYY-MM-DD') AS date, o.minutes, o.customer_name AS "customerName",
  o.hiw_kundnr AS "hiwKundnr", o.note, o.status, d.display_name AS "decidedByName",
  o.decided_at AS "decidedAt", o.reject_reason AS "rejectReason", o.version
  FROM overtime o JOIN users u ON u.id = o.user_id LEFT JOIN users d ON d.id = o.decided_by`;

/** Überstunden: eintragen (jeder für sich), freigeben und auswerten (Freigeber und Admins). */
export function overtimeRoutes(app: FastifyInstance, db: Db) {
  const one = async (id: string) => (await db.query<OvertimeRow>(`${select} WHERE o.id = $1`, [id])).rows[0];
  const approver = async (req: FastifyRequest, reply: FastifyReply) => {
    if (!canApprove(req.user)) return reply.code(403).send({ error: "Keine Berechtigung" });
  };
  const inRange = async (q: z.infer<typeof rangeQuery>) =>
    (await db.query<OvertimeRow>(
      `${select} WHERE ($1::date IS NULL OR o.work_date >= $1) AND ($2::date IS NULL OR o.work_date <= $2)
       ORDER BY o.work_date, u.display_name, o.created_at`,
      [q.from ?? null, q.to ?? null],
    )).rows;

  /** Eigene Einträge, neueste zuerst */
  app.get("/overtime", async (req) =>
    (await db.query(`${select} WHERE o.user_id = $1 ORDER BY o.work_date DESC, o.created_at DESC LIMIT 1000`, [req.user.id])).rows);

  /** Für die Markierung in der App: darf ich freigeben, und wie viele Einträge warten auf mich? */
  app.get("/overtime/pending", async (req) => {
    if (!canApprove(req.user)) return { canApprove: false, count: 0 };
    const r = await db.query(
      `SELECT count(*)::int AS count FROM overtime WHERE status = 'offen' AND ($1 OR user_id <> $2)`,
      [req.user.role === "admin", req.user.id],
    );
    return { canApprove: true, count: r.rows[0].count };
  });

  /** Einträge aller Mitarbeiter: alle offenen, dazu die entschiedenen im Zeitraum */
  app.get("/overtime/all", { preHandler: approver }, async (req) => {
    const q = rangeQuery.parse(req.query);
    return (await db.query(
      `${select} WHERE o.status = 'offen'
         OR (($1::date IS NULL OR o.work_date >= $1) AND ($2::date IS NULL OR o.work_date <= $2))
       ORDER BY o.work_date DESC, u.display_name, o.created_at DESC`,
      [q.from ?? null, q.to ?? null],
    )).rows;
  });

  app.get("/overtime/export", { preHandler: approver }, async (req, reply) => {
    const file = await overtimeWorkbook(await inRange(rangeQuery.parse(req.query)));
    return reply
      .header("content-type", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      .header("content-disposition", 'attachment; filename="Ueberstunden.xlsx"')
      .send(file);
  });

  app.post("/overtime", async (req, reply) => {
    const b = entryBody.parse(req.body);
    const r = await db.query(
      `INSERT INTO overtime (user_id, work_date, minutes, customer_name, hiw_kundnr, note)
       VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
      [req.user.id, b.date, b.minutes, b.customerName, b.customerName ? b.hiwKundnr ?? null : null, b.note],
    );
    return reply.code(201).send(await one(r.rows[0].id));
  });

  /** Eigenen Eintrag ändern, solange er nicht freigegeben ist. Ein abgelehnter Eintrag wird wieder offen. */
  app.put<{ Params: { id: string } }>("/overtime/:id", async (req, reply) => {
    const b = entryBody.parse(req.body);
    const r = await db.query(
      `UPDATE overtime SET work_date = $3, minutes = $4, customer_name = $5, hiw_kundnr = $6, note = $7,
         status = 'offen', decided_by = NULL, decided_at = NULL, reject_reason = NULL, version = version + 1
       WHERE id = $1 AND user_id = $2 AND status <> 'freigegeben'`,
      [req.params.id, req.user.id, b.date, b.minutes, b.customerName, b.customerName ? b.hiwKundnr ?? null : null, b.note],
    );
    if (!r.rowCount) return notChangeable(req.params.id, req.user.id, reply);
    return one(req.params.id);
  });

  app.delete<{ Params: { id: string } }>("/overtime/:id", async (req, reply) => {
    const r = await db.query("DELETE FROM overtime WHERE id = $1 AND user_id = $2 AND status <> 'freigegeben'",
      [req.params.id, req.user.id]);
    if (!r.rowCount) return notChangeable(req.params.id, req.user.id, reply);
    return { ok: true };
  });

  async function notChangeable(id: string, userId: string, reply: FastifyReply) {
    const own = await db.query("SELECT 1 FROM overtime WHERE id = $1 AND user_id = $2", [id, userId]);
    return own.rowCount
      ? reply.code(409).send({ error: "Der Eintrag ist schon freigegeben und lässt sich nicht mehr ändern." })
      : reply.code(404).send({ error: "Eintrag nicht gefunden" });
  }

  const decisionBody = z.object({
    status: z.enum(["freigegeben", "abgelehnt"]),
    reason: text(500),
    version: z.number().int(),
  }).refine((b) => b.status === "freigegeben" || b.reason, "Bitte einen Grund für die Ablehnung angeben");

  /** Freigeben oder ablehnen; auch eine frühere Entscheidung lässt sich so korrigieren. */
  app.post<{ Params: { id: string } }>("/overtime/:id/decision", { preHandler: approver }, async (req, reply) => {
    const b = decisionBody.parse(req.body);
    const entry = await one(req.params.id);
    if (!entry) return reply.code(404).send({ error: "Eintrag nicht gefunden" });
    if (entry.userId === req.user.id && req.user.role !== "admin") {
      return reply.code(403).send({ error: "Eigene Überstunden muss jemand anderes freigeben." });
    }
    const r = await db.query(
      `UPDATE overtime SET status = $3, reject_reason = $4, decided_by = $5, decided_at = now(), version = version + 1
       WHERE id = $1 AND version = $2`,
      [entry.id, b.version, b.status, b.status === "abgelehnt" ? b.reason : null, req.user.id],
    );
    if (!r.rowCount) return reply.code(409).send({ error: "Der Eintrag wurde inzwischen geändert. Bitte die Liste neu laden." });
    return one(entry.id);
  });
}
