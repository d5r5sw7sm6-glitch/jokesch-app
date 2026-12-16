import type { FastifyReply, FastifyRequest } from "fastify";
import type { Db } from "./db.js";
import { OpenCloudError, type OpenCloud } from "./opencloud.js";

export type Role = "admin" | "projektleiter" | "mitarbeiter";

export interface AppUser {
  id: string;
  opencloudId: string;
  username: string;
  displayName: string;
  email: string | null;
  role: Role;
  active: boolean;
}

declare module "fastify" {
  interface FastifyRequest {
    user: AppUser;
    token: string;
  }
}

export const userColumns = `id, opencloud_id AS "opencloudId", username, display_name AS "displayName",
  email, role, active`;

const TTL_MS = 5 * 60 * 1000;

/**
 * Prüft das OpenCloud-Token (Bearer) über GET /graph/v1.0/me und legt den
 * Mitarbeiter beim ersten Login in der App-Datenbank an.
 */
export function createAuth(db: Db, oc: OpenCloud, adminUsernames: string[]) {
  const cache = new Map<string, { opencloudId: string; until: number }>();

  async function resolve(token: string): Promise<AppUser> {
    const now = Date.now();
    let opencloudId = cache.get(token)?.until! > now ? cache.get(token)!.opencloudId : undefined;
    if (!opencloudId) {
      const me = await oc.me(token);
      const role: Role = adminUsernames.includes(me.username.toLowerCase()) ? "admin" : "mitarbeiter";
      await db.query(
        `INSERT INTO users (opencloud_id, username, display_name, email, role)
         VALUES ($1, $2, $3, $4, $5)
         ON CONFLICT (opencloud_id) DO UPDATE
           SET username = EXCLUDED.username, display_name = EXCLUDED.display_name, email = EXCLUDED.email`,
        [me.id, me.username, me.displayName, me.email, role],
      );
      opencloudId = me.id;
      cache.set(token, { opencloudId, until: now + TTL_MS });
      if (cache.size > 5000) for (const [k, v] of cache) if (v.until <= now) cache.delete(k);
    }
    const r = await db.query(`SELECT ${userColumns} FROM users WHERE opencloud_id = $1`, [opencloudId]);
    return r.rows[0] as AppUser;
  }

  return async function authenticate(req: FastifyRequest, reply: FastifyReply) {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7).trim() : "";
    if (!token) return reply.code(401).send({ error: "Nicht angemeldet" });
    try {
      const user = await resolve(token);
      if (!user.active) return reply.code(403).send({ error: "Konto ist deaktiviert" });
      req.user = user;
      req.token = token;
    } catch (e) {
      if (e instanceof OpenCloudError && (e.status === 401 || e.status === 403)) {
        return reply.code(401).send({ error: "Anmeldung abgelaufen" });
      }
      throw e;
    }
  };
}

export function requireRole(...roles: Role[]) {
  return async (req: FastifyRequest, reply: FastifyReply) => {
    if (!roles.includes(req.user.role)) return reply.code(403).send({ error: "Keine Berechtigung" });
  };
}
