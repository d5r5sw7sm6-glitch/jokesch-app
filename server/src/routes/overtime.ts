import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { managesUsers, requireRight as need } from "../auth.js";
import type { Db } from "../db.js";
import type { Mailer } from "../mail.js";
import type { News } from "../news.js";
import {
  accountOf, accounts, bookTimeOff, canApprove, canBook, canView, createEntry, decide, deleteBooking, deleteEntry,
  entriesInRange, entriesOf, openFor, recentlyDecided, setStart, updateEntry, type OvertimeRow,
} from "../overtime.js";
import { overtimeWorkbook } from "../overtime-excel.js";
import { recipients, requestMail } from "../overtime-mail.js";
import { refuseChanged, rememberSaved, requestId } from "../repeats.js";

export const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Ungültiges Datum")
  .refine((s) => {
    const d = new Date(`${s}T00:00:00Z`);
    return !Number.isNaN(d.getTime()) && d.toISOString().startsWith(s);
  }, "Ungültiges Datum");
export const text = (max: number) => z.string().trim().max(max, `Höchstens ${max} Zeichen`).nullish().transform((s) => s || null);
const minutes = z.number().int().min(1, "Bitte eine Dauer angeben").max(1440, "Höchstens 24 Stunden je Eintrag");

const entryBody = z.object({
  kind: z.enum(["ueberstunden", "freizeit"]).default("ueberstunden"),
  date: day,
  minutes,
  customerName: text(200),
  hiwKundnr: z.number().int().positive().max(2_147_483_647).nullish(),
  note: text(1000),
});

export const decisionBody = z.object({
  status: z.enum(["freigegeben", "abgelehnt"]),
  reason: text(500),
  version: z.coerce.number().int(),
});

/** Überstunden und Freizeit: eintragen (jeder für sich), Übersicht, Freigabe und Buchungen (je nach Recht). */
export function overtimeRoutes(app: FastifyInstance, db: Db, opts: { mailer: Mailer | null; publicUrl?: string; news: News }) {
  /** Mitteilung und E-Mail im Hintergrund: Der Eintrag ist gespeichert, auch wenn das Postfach gerade nicht erreichbar ist. */
  function notify(e: OvertimeRow) {
    opts.news.overtimeRequest(e);
    const { mailer } = opts;
    if (!mailer) return;
    void (async () => {
      const to = await recipients(db, e.userId);
      if (!to.length) return;
      const mail = await requestMail(db, e, opts.publicUrl);
      for (const address of to) {
        await mailer.send({ to: address, ...mail })
          .catch((err: Error) => app.log.error(`E-Mail zum Antrag ${e.id} nicht verschickt: ${err.message}`));
      }
    })().catch((err: Error) => app.log.error(`E-Mail zum Antrag ${e.id} nicht verschickt: ${err.message}`));
  }

  const account = async (userId: string) => ({ account: await accountOf(db, userId), entries: await entriesOf(db, userId) });

  /** Eigener Stand und eigene Einträge */
  app.get("/overtime", async (req) => account(req.user.id));

  /** Rechte und Zahl der Anträge, die auf mich warten (Markierung in der App) */
  app.get("/overtime/pending", async (req) => ({
    canView: canView(req.user),
    canApprove: canApprove(req.user),
    canBook: canBook(req.user),
    count: canApprove(req.user) ? (await openFor(db, req.user)).length : 0,
  }));

  app.post("/overtime", async (req, reply) => {
    const { id, ...b } = entryBody.extend({ id: requestId }).parse(req.body);
    refuseChanged(id, b);
    const { entry, repeated } = await createEntry(db, req.user, b, id);
    if (!repeated) {
      rememberSaved(id, b);
      notify(entry);
    }
    return reply.code(201).send(entry);
  });

  app.put<{ Params: { id: string } }>("/overtime/:id", async (req) => {
    const e = await updateEntry(db, req.user, req.params.id, entryBody.parse(req.body));
    notify(e);
    return e;
  });

  app.delete<{ Params: { id: string } }>("/overtime/:id", async (req) => {
    await deleteEntry(db, req.user, req.params.id);
    opts.news.requestsChanged();
    return { ok: true };
  });

  // Freigabe
  app.get("/overtime/requests", { preHandler: need(canApprove) }, async (req) => ({
    open: await openFor(db, req.user),
    decided: await recentlyDecided(db),
  }));

  app.post<{ Params: { id: string } }>("/overtime/:id/decision", { preHandler: need(canApprove) }, async (req) => {
    const e = await decide(db, req.user, req.params.id, decisionBody.parse(req.body));
    opts.news.overtimeDecided(e, req.user.id);
    return e;
  });

  // Übersicht; wer buchen darf, braucht sie ebenfalls
  const overview = need((u) => canView(u) || canBook(u));
  app.get("/overtime/accounts", { preHandler: overview }, async () => accounts(db));
  app.get<{ Params: { userId: string } }>("/overtime/accounts/:userId", { preHandler: overview }, async (req) => account(req.params.userId));

  app.get("/overtime/export", { preHandler: overview }, async (req, reply) => {
    const q = z.object({ from: day.optional(), to: day.optional() }).parse(req.query);
    const file = await overtimeWorkbook(await entriesInRange(db, q.from, q.to), await accounts(db));
    return reply
      .header("content-type", "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet")
      .header("content-disposition", 'attachment; filename="Ueberstunden.xlsx"')
      .send(file);
  });

  // Buchungen des Büros
  app.post("/overtime/bookings", { preHandler: need(canBook) }, async (req, reply) => {
    const { id, ...b } = z.object({ id: requestId, userId: z.string().uuid(), date: day, minutes, note: text(1000) }).parse(req.body);
    refuseChanged(id, b);
    const { entry, repeated } = await bookTimeOff(db, req.user, b, id);
    if (!repeated) {
      rememberSaved(id, b);
      opts.news.overtimeDecided(entry, req.user.id);
    }
    return reply.code(201).send(entry);
  });
  app.delete<{ Params: { id: string } }>("/overtime/bookings/:id", { preHandler: need(canBook) }, async (req) => {
    await deleteBooking(db, req.user, req.params.id);
    return { ok: true };
  });
  app.put<{ Params: { userId: string } }>("/overtime/accounts/:userId/start", { preHandler: need(canBook) }, async (req) => {
    const b = z.object({ minutes: z.number().int().min(-600_000).max(600_000) }).parse(req.body);
    return setStart(db, req.user, req.params.userId, b.minutes);
  });

  /** Test-E-Mail an einen Mitarbeiter; Fehler des Postfachs werden angezeigt statt nur protokolliert. */
  app.post("/overtime/mail-test", { preHandler: need(managesUsers) }, async (req, reply) => {
    const { userId } = z.object({ userId: z.string().uuid() }).parse(req.body);
    if (!opts.mailer) return reply.code(503).send({ error: "Das Postfach für E-Mails ist auf dem Server noch nicht eingerichtet." });
    const to = (await db.query("SELECT email FROM users WHERE id = $1", [userId])).rows[0]?.email as string | undefined;
    if (!to) return reply.code(400).send({ error: "Für diesen Mitarbeiter ist keine E-Mail-Adresse gespeichert." });
    const body = "Diese Test-E-Mail zeigt, dass die Jokesch-App dich über neue Anträge informieren kann.";
    try {
      await opts.mailer.send({ to, subject: "Test der Jokesch-App", text: body, html: `<p>${body}</p>` });
    } catch (e) {
      req.log.error(`Test-E-Mail fehlgeschlagen: ${(e as Error).message}`);
      return reply.code(502).send({ error: `Die E-Mail wurde nicht angenommen: ${(e as Error).message}` });
    }
    return { ok: true };
  });
}
