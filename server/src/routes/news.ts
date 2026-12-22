import type { FastifyInstance } from "fastify";
import { z } from "zod";
import type { Db } from "../db.js";
import type { News } from "../news.js";

/** Neuigkeiten des Benutzers und die Geräte, die Mitteilungen bekommen */
export function newsRoutes(app: FastifyInstance, db: Db, news: News) {
  app.get("/news", async (req) => news.list(req.user));

  app.post("/news/read", async (req) => {
    const { ids } = z.object({ ids: z.array(z.string().uuid()).max(1000) }).parse(req.body);
    await news.markRead(req.user.id, ids);
    return { ok: true };
  });

  /** Gerät anmelden (bei jedem Start der App); es gehört immer dem, der gerade angemeldet ist. */
  app.post("/devices", async (req) => {
    const b = z.object({ token: z.string().regex(/^[0-9a-f]{32,400}$/i, "Ungültige Gerätekennung"), sandbox: z.boolean() }).parse(req.body);
    await db.query(
      `INSERT INTO devices (token, user_id, session_hash, sandbox) VALUES ($1, $2, $3, $4)
       ON CONFLICT (token) DO UPDATE SET user_id = $2, session_hash = $3, sandbox = $4, updated_at = now()`,
      [b.token.toLowerCase(), req.user.id, req.sessionHash, b.sandbox]);
    return { ok: true };
  });
}
