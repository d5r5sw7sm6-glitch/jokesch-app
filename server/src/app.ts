import Fastify from "fastify";
import { ZodError } from "zod";
import { authRoutes, createAuth, createLogin } from "./auth.js";
import type { Config } from "./config.js";
import type { Db } from "./db.js";
import { CalendarError, type CalendarProvider } from "./calendar.js";
import { HiwCategoryCache, HiwError, type HiwCustomerProvider } from "./hiw.js";
import { fileRoutes } from "./routes/files.js";
import { hiwRoutes } from "./routes/hiw.js";
import { calendarRoutes } from "./routes/calendar.js";
import { chatRoutes } from "./routes/chats.js";
import { customerRoutes } from "./routes/customers.js";
import type { Mailer } from "./mail.js";
import { News } from "./news.js";
import { OvertimeError } from "./overtime.js";
import { approvalPages } from "./routes/approval-public.js";
import { newsRoutes } from "./routes/news.js";
import { overtimeRoutes } from "./routes/overtime.js";
import { projectRoutes } from "./routes/projects.js";
import { publicShareRoutes } from "./routes/shares-public.js";
import { userRoutes } from "./routes/users.js";
import { DATA_FOLDER, StorageError, type Storage } from "./storage.js";

/**
 * Nur Caddy darf die Adresse des Besuchers mitteilen (X-Forwarded-For). Caddy läuft auf derselben Maschine und kommt
 * über das Docker-Netz an; Geräte im Büronetz, die Port 8090 direkt aufrufen, könnten sonst eine falsche Adresse angeben.
 */
const TRUSTED_PROXIES = ["loopback", "172.16.0.0/12"];

export function buildApp(opts: {
  db: Db;
  storage: Storage;
  config: Pick<Config, "PROJECT_FOLDERS" | "MAX_UPLOAD_MB" | "PUBLIC_URL">;
  /** Google-Kalender; null = nicht eingerichtet (Kalender-Routen antworten mit 503) */
  calendar?: CalendarProvider | null;
  /** HIW-Kundensuche; null = nicht eingerichtet (antwortet mit 503) */
  hiw?: HiwCustomerProvider | null;
  /** E-Mail-Versand; null = kein Postfach eingerichtet */
  mailer?: Mailer | null;
  /** Neuigkeiten und Mitteilungen; fehlt = ohne Mitteilungen ans iPhone */
  news?: News;
  logger?: boolean;
}) {
  const app = Fastify({ logger: opts.logger ?? false, trustProxy: TRUSTED_PROXIES });
  const news = opts.news ?? new News(opts.db);
  const maxUploadBytes = opts.config.MAX_UPLOAD_MB * 1024 * 1024;

  // Datei-Uploads kommen als Rohdaten und werden direkt auf die Platte gestreamt
  app.addContentTypeParser("application/octet-stream", (_req, payload, done) => done(null, payload));

  app.setErrorHandler((err, req, reply) => {
    if (err instanceof ZodError) {
      return reply.code(400).send({ error: err.issues[0]?.message ?? "Ungültige Eingabe", details: err.issues });
    }
    if (err instanceof CalendarError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof HiwError) {
      req.log.warn(err.message);
      return reply.code(err.status).send({ error: err.userMessage ?? "HIW ist gerade nicht erreichbar. Bitte Kunde von Hand eintragen." });
    }
    if (err instanceof OvertimeError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof StorageError) return reply.code(err.status).send({ error: err.message });
    if ((err as { code?: string }).code === "22P02") return reply.code(404).send({ error: "Nicht gefunden" });
    req.log.error(err);
    const status = (err as { statusCode?: number }).statusCode ?? 500;
    return reply.code(status).send({ error: status === 500 ? "Interner Fehler" : (err as Error).message });
  });

  // Prüft auch die Datenbank: Ein Server, der nur noch wartet, soll nicht als gesund gelten
  app.get("/health", async (req, reply) => {
    try {
      await opts.db.query("SELECT 1");
      return { ok: true };
    } catch (e) {
      req.log.error(e);
      return reply.code(503).send({ ok: false });
    }
  });

  const login = createLogin(opts.db);
  const categories = new HiwCategoryCache(opts.hiw ?? null);
  publicShareRoutes(app, opts.db, opts.storage);
  approvalPages(app, opts.db, login, news, opts.config.PUBLIC_URL);

  app.register(async (api) => {
    authRoutes(api, login);
    api.register(async (secured) => {
      // vor dem Lesen des Inhalts, damit Unangemeldete dem Server keine großen Datenmengen schicken können
      secured.addHook("onRequest", createAuth(opts.db));
      userRoutes(secured, opts.db, categories);
      customerRoutes(secured, opts.db);
      projectRoutes(secured, opts.db, {
        storage: opts.storage,
        folders: opts.config.PROJECT_FOLDERS,
        maxUploadBytes,
        publicUrl: opts.config.PUBLIC_URL,
        news,
      });
      // Bereich „Daten“: Ordner und Dateien ohne Projekt, für alle angemeldeten Mitarbeiter
      fileRoutes(secured, "/daten", opts.storage, maxUploadBytes, async () => {
        await opts.storage.createFolder("", DATA_FOLDER);
        return DATA_FOLDER;
      });
      chatRoutes(secured, opts.db, { maxUploadBytes, news });
      newsRoutes(secured, opts.db, news);
      secured.register(async (c) => calendarRoutes(c, opts.calendar ?? null, categories, opts.db, news));
      overtimeRoutes(secured, opts.db, { mailer: opts.mailer ?? null, publicUrl: opts.config.PUBLIC_URL, news });
      hiwRoutes(secured, opts.hiw ?? null, categories);
    });
  }, { prefix: "/api" });

  return app;
}
