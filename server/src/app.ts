import Fastify from "fastify";
import { ZodError } from "zod";
import { AddressGuard } from "./address-guard.js";
import { authRoutes, createAuth, createLogin, hideNewRoles } from "./auth.js";
import { BookingError, Bookings } from "./booking.js";
import type { Config } from "./config.js";
import type { Db } from "./db.js";
import { CalendarError, type CalendarProvider } from "./calendar.js";
import { HiwArticleCache, HiwCategoryCache, HiwError, type HiwCustomerProvider } from "./hiw.js";
import { fileRoutes } from "./routes/files.js";
import { hiwRoutes } from "./routes/hiw.js";
import { calendarRoutes } from "./routes/calendar.js";
import { chatRoutes } from "./routes/chats.js";
import { customerRoutes } from "./routes/customers.js";
import { DeliveryNoteError } from "./delivery-notes.js";
import { deliveryNoteRoutes } from "./routes/delivery-notes.js";
import { COMPANY } from "./company.js";
import { termsFromWebsite, type TermsProvider } from "./terms.js";
import type { Mailer } from "./mail.js";
import { LeaveError } from "./leave.js";
import { LeaveCalendar } from "./leave-calendar.js";
import { News } from "./news.js";
import { OvertimeError } from "./overtime.js";
import { approvalPages } from "./routes/approval-public.js";
import { leaveRoutes } from "./routes/leave.js";
import { newsRoutes } from "./routes/news.js";
import { overtimeRoutes } from "./routes/overtime.js";
import { PrivateCalendars } from "./private-calendar.js";
import { ProMapStore } from "./promap.js";
import { projectRoutes } from "./routes/projects.js";
import { bookingAdmin } from "./routes/booking-admin.js";
import { bookingApi, bookingPages } from "./routes/booking-public.js";
import { privateCalendarRoutes } from "./routes/private-calendar.js";
import { promapRoutes } from "./routes/promap.js";
import { publicShareRoutes } from "./routes/shares-public.js";
import { securityRoutes } from "./routes/security.js";
import { UserError, userRoutes } from "./routes/users.js";
import { websiteRoutes } from "./routes/website.js";
import { DATA_FOLDER, StorageError, type Storage } from "./storage.js";
import { LoginThrottle, TRUSTED_PROXIES } from "./throttle.js";
import { TwoFactor } from "./two-factor.js";

export function buildApp(opts: {
  db: Db;
  storage: Storage;
  config: Pick<Config, "PROJECT_FOLDERS" | "MAX_UPLOAD_MB" | "PUBLIC_URL"> & Partial<Pick<Config, "WEBSITE_MAIL_TO" | "WEBSITE_ORIGINS">>;
  /** Google-Kalender; null = nicht eingerichtet (Kalender-Routen antworten mit 503) */
  calendar?: CalendarProvider | null;
  /** HIW-Kundensuche; null = nicht eingerichtet (antwortet mit 503) */
  hiw?: HiwCustomerProvider | null;
  /** E-Mail-Versand; null = kein Postfach eingerichtet */
  mailer?: Mailer | null;
  /** AGB als Anhang für Kunden; fehlt = von der Website laden */
  terms?: TermsProvider;
  /** Online-Terminbuchung; fehlt = mit `calendar` */
  bookings?: Bookings;
  /** Neuigkeiten und Mitteilungen; fehlt = ohne Mitteilungen ans iPhone */
  news?: News;
  /** Freie Tage im Firmenkalender; fehlt = mit `calendar` */
  leaveCalendar?: LeaveCalendar;
  /** Private Zeiten im Firmenkalender; fehlt = mit `calendar` */
  privateCalendars?: PrivateCalendars;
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
    if (err instanceof BookingError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof LeaveError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof OvertimeError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof DeliveryNoteError) return reply.code(err.status).send({ error: err.message });
    if (err instanceof UserError) return reply.code(err.status).send({ error: err.message });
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

  const throttle = new LoginThrottle();
  const guard = new AddressGuard(opts.db, (b) => news.addressBlocked(b), (address) => {
    throttle.forget(address);
    news.addressReleased(address);
  });
  const twoFactor = new TwoFactor(opts.db);
  const login = createLogin(opts.db, throttle, guard, twoFactor);
  const categories = new HiwCategoryCache(opts.hiw ?? null);
  publicShareRoutes(app, opts.db, opts.storage, guard);
  approvalPages(app, opts.db, login, news, opts.config.PUBLIC_URL);
  const booking = {
    db: opts.db, bookings: opts.bookings ?? new Bookings(opts.db, opts.calendar ?? null), mailer: opts.mailer ?? null, storage: opts.storage, news, publicUrl: opts.config.PUBLIC_URL,
  };
  bookingPages(app, booking);
  bookingAdmin(app, login, booking);

  app.register(async (api) => {
    api.addHook("preSerialization", hideNewRoles);
    authRoutes(api, login);
    websiteRoutes(api, {
      storage: opts.storage,
      mailer: opts.mailer ?? null,
      mailTo: opts.config.WEBSITE_MAIL_TO,
      origins: opts.config.WEBSITE_ORIGINS ?? [],
    });
    api.register(async (c) => bookingApi(c, { ...booking, origins: opts.config.WEBSITE_ORIGINS ?? [] }));
    api.register(async (secured) => {
      // vor dem Lesen des Inhalts, damit Unangemeldete dem Server keine großen Datenmengen schicken können
      secured.addHook("onRequest", createAuth(opts.db));
      userRoutes(secured, opts.db, categories, twoFactor);
      securityRoutes(secured, opts.db, { guard, twoFactor, throttle });
      customerRoutes(secured, opts.db);
      projectRoutes(secured, opts.db, {
        storage: opts.storage,
        folders: opts.config.PROJECT_FOLDERS,
        maxUploadBytes,
        publicUrl: opts.config.PUBLIC_URL,
        news,
      });
      // Bereich „Daten“: Ordner und Dateien ohne Projekt, für alle angemeldeten Mitarbeiter
      fileRoutes(secured, opts.db, "/daten", opts.storage, maxUploadBytes, async () => {
        await opts.storage.createFolder("", DATA_FOLDER);
        return DATA_FOLDER;
      });
      promapRoutes(secured, new ProMapStore(opts.db, opts.storage.root));
      chatRoutes(secured, opts.db, { maxUploadBytes, news });
      newsRoutes(secured, opts.db, news);
      secured.register(async (c) => {
        calendarRoutes(c, opts.calendar ?? null, categories, opts.db, news);
        privateCalendarRoutes(c, opts.privateCalendars ?? new PrivateCalendars(opts.db, opts.calendar ?? null));
      });
      overtimeRoutes(secured, opts.db, { mailer: opts.mailer ?? null, publicUrl: opts.config.PUBLIC_URL, news });
      leaveRoutes(secured, opts.db, {
        news, calendar: opts.calendar ?? null, leaveCalendar: opts.leaveCalendar ?? new LeaveCalendar(opts.db, opts.calendar ?? null),
      });
      deliveryNoteRoutes(secured, opts.db, {
        storage: opts.storage,
        mailer: opts.mailer ?? null,
        articles: new HiwArticleCache(opts.hiw ?? null, (m) => app.log.warn(m)),
        terms: opts.terms ?? termsFromWebsite(COMPANY.termsUrl, (m) => app.log.warn(m)),
      });
      hiwRoutes(secured, opts.hiw ?? null, categories);
    });
  }, { prefix: "/api" });

  return app;
}
