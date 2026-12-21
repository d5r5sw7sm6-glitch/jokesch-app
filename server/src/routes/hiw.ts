import type { FastifyInstance } from "fastify";
import { z } from "zod";
import type { HiwCustomerProvider } from "../hiw.js";

const searchQuery = z.object({ q: z.string().trim().max(120).default("") });

/** Kundensuche in HIW, z. B. beim Anlegen eines Termins. Nur lesen. */
export function hiwRoutes(app: FastifyInstance, hiw: HiwCustomerProvider | null) {
  app.get("/hiw/customers", async (req, reply) => {
    if (!hiw) return reply.code(503).send({ error: "Die HIW-Kundensuche ist auf dem Server noch nicht eingerichtet." });
    const { q } = searchQuery.parse(req.query);
    if (q.length < 2) return [];
    return hiw.search(q);
  });
}
