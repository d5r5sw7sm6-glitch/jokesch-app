import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { managesProjects, requireRight, seesAllProjects } from "../auth.js";
import type { Db } from "../db.js";
import { refuseChanged, rememberSaved, requestId } from "../repeats.js";

const cols = (t = "") => `${t}id, ${t}name, ${t}contact_name AS "contactName", ${t}email, ${t}phone,
  ${t}address, ${t}zip, ${t}city, ${t}notes, ${t}hiw_id AS "hiwId", ${t}created_at AS "createdAt"`;
const columns = cols();

const body = z.object({
  name: z.string().trim().min(1).max(200),
  contactName: z.string().trim().max(200).nullish(),
  email: z.string().trim().email().nullish().or(z.literal("")),
  phone: z.string().trim().max(50).nullish(),
  address: z.string().trim().max(500).nullish(),
  zip: z.string().trim().max(10).nullish(),
  city: z.string().trim().max(100).nullish(),
  notes: z.string().max(5000).nullish(),
});

export function customerRoutes(app: FastifyInstance, db: Db) {
  /** Wer Projekte verwalten oder alle sehen darf, sieht alle Kunden, alle anderen nur Kunden ihrer sichtbaren Projekte. */
  app.get("/customers", async (req) => {
    const r =
      managesProjects(req.user) || seesAllProjects(req.user)
        ? await db.query(`SELECT ${columns} FROM customers ORDER BY name`)
        : await db.query(
            `SELECT DISTINCT ${cols("c.")} FROM customers c
             JOIN projects p ON p.customer_id = c.id
             LEFT JOIN project_members m ON m.project_id = p.id AND m.user_id = $1
             WHERE p.all_members OR m.user_id IS NOT NULL ORDER BY c.name`,
            [req.user.id],
          );
    return r.rows;
  });

  const manage = { preHandler: requireRight(managesProjects) };

  app.post("/customers", manage, async (req, reply) => {
    const { id, ...b } = body.extend({ id: requestId }).parse(req.body);
    refuseChanged(id, b);
    const r = await db.query(
      `INSERT INTO customers (id, name, contact_name, email, phone, address, zip, city, notes)
       VALUES (COALESCE($9, gen_random_uuid()), $1, $2, $3, $4, $5, $6, $7, $8) ON CONFLICT (id) DO NOTHING RETURNING ${columns}`,
      [b.name, b.contactName ?? null, b.email || null, b.phone || null, b.address || null, b.zip || null,
       b.city || null, b.notes ?? null, id ?? null],
    );
    // Beim ersten Versuch schon gespeichert, nur die Antwort kam nicht an
    if (!r.rowCount) return reply.code(201).send((await db.query(`SELECT ${columns} FROM customers WHERE id = $1`, [id])).rows[0]);
    rememberSaved(id, b);
    return reply.code(201).send(r.rows[0]);
  });

  app.patch<{ Params: { id: string } }>("/customers/:id", manage, async (req, reply) => {
    const b = body.partial().parse(req.body);
    const r = await db.query(
      `UPDATE customers SET name = COALESCE($2, name), contact_name = COALESCE($3, contact_name),
         email = COALESCE($4, email), phone = COALESCE($5, phone), address = COALESCE($6, address),
         notes = COALESCE($7, notes), zip = COALESCE($8, zip), city = COALESCE($9, city)
       WHERE id = $1 RETURNING ${columns}`,
      [req.params.id, b.name ?? null, b.contactName ?? null, b.email ?? null, b.phone ?? null, b.address ?? null,
       b.notes ?? null, b.zip ?? null, b.city ?? null],
    );
    if (!r.rowCount) return reply.code(404).send({ error: "Kunde nicht gefunden" });
    return r.rows[0];
  });
}
