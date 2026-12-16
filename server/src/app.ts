import Fastify from "fastify";
import { ZodError } from "zod";
import { createAuth } from "./auth.js";
import type { Config } from "./config.js";
import type { Db } from "./db.js";
import { OpenCloudError, type OpenCloud } from "./opencloud.js";
import { customerRoutes } from "./routes/customers.js";
import { projectRoutes } from "./routes/projects.js";
import { userRoutes } from "./routes/users.js";

export function buildApp(opts: { db: Db; oc: OpenCloud; config: Pick<Config, "ADMIN_USERNAMES" | "PROJECT_FOLDERS">; logger?: boolean }) {
  const app = Fastify({ logger: opts.logger ?? false });

  app.setErrorHandler((err, req, reply) => {
    if (err instanceof ZodError) return reply.code(400).send({ error: "Ungültige Eingabe", details: err.issues });
    if (err instanceof OpenCloudError) {
      req.log.error(err);
      return reply.code(502).send({ error: "OpenCloud hat die Anfrage abgelehnt", detail: err.message });
    }
    if ((err as { code?: string }).code === "22P02") return reply.code(404).send({ error: "Nicht gefunden" });
    req.log.error(err);
    const status = (err as { statusCode?: number }).statusCode ?? 500;
    return reply.code(status).send({ error: status === 500 ? "Interner Fehler" : (err as Error).message });
  });

  app.get("/health", async () => ({ ok: true }));

  app.register(async (api) => {
    api.addHook("preHandler", createAuth(opts.db, opts.oc, opts.config.ADMIN_USERNAMES));
    userRoutes(api, opts.db);
    customerRoutes(api, opts.db);
    projectRoutes(api, opts.db, opts.oc, opts.config.PROJECT_FOLDERS);
  }, { prefix: "/api" });

  return app;
}
