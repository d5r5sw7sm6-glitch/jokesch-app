import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { requireRight as need } from "../auth.js";
import type { CalendarEvent, CalendarProvider } from "../calendar.js";
import type { Db } from "../db.js";
import {
  absences, accountDetail, accountRows, addBlock, approvesLeave, approvesTimeOff, blocksOf, checkRequest, createRequest, decideRequest,
  managesLeave, openLeaveFor, overview, removeBlock, requestCancel, requestDetail, requestsFor, rulesLog, saveAccount, withdraw,
  LeaveError, type LeaveRow,
} from "../leave.js";
import { daysOf, type LeaveCalendar } from "../leave-calendar.js";
import { addDays, holidays, yearOf } from "../leave-days.js";
import { isOwnEvent, type News } from "../news.js";
import { berlinDay } from "../overtime.js";
import { refuseChanged, rememberSaved, requestId } from "../repeats.js";
import { day, text } from "./overtime.js";

const DAY = 86_400_000;
/** So weit voraus übernimmt der Abgleich Termine aus HIW */
const HIW_DAYS = 60;

const halfDays = (min: number, max: number) => z.number().min(min).max(max).multipleOf(0.5, "Bitte ganze oder halbe Tage eintragen");
const year = z.coerce.number().int().min(2020).max(2100);
const thisYear = () => yearOf(berlinDay(new Date()));
const yearQuery = (q: unknown) => z.object({ year: year.optional() }).parse(q).year ?? thisYear();

const requestBody = z.object({
  id: requestId,
  kind: z.enum(["urlaub", "ueberstunden", "sonderurlaub", "unbezahlt"]),
  from: day,
  to: day,
  portion: z.enum(["ganz", "vormittag", "nachmittag", "stunden"]).default("ganz"),
  minutes: z.number().int().min(15, "Mindestens 15 Minuten").max(480, "Höchstens 8 Stunden").multipleOf(15, "Bitte in Viertelstunden eintragen").nullish(),
  firstHalf: z.boolean().default(false),
  lastHalf: z.boolean().default(false),
  note: text(1000),
  /** Die Buchhaltung trägt für diesen Mitarbeiter ein */
  userId: z.string().uuid().nullish(),
}).refine((b) => b.to >= b.from, "Das Ende liegt vor dem Anfang")
  .refine((b) => b.from >= "2020-01-01" && yearOf(b.to) <= thisYear() + 1, "Bitte höchstens bis zum Ende des nächsten Jahres planen")
  .refine((b) => b.portion !== "stunden" || (b.kind === "ueberstunden" && b.from === b.to), "Einzelne Stunden gehen nur an einem Tag und nur mit Überstunden")
  .refine((b) => b.portion !== "stunden" || b.minutes, "Bitte die Stunden angeben")
  .transform((b) => {
    const one = b.from === b.to;
    return {
      ...b, portion: one ? b.portion : "ganz" as const, minutes: b.portion === "stunden" ? b.minutes ?? null : null,
      firstHalf: !one && b.firstHalf, lastHalf: !one && b.lastHalf,
    };
  });

const accountBody = z.object({
  /** Kennung der Korrektur */
  id: requestId,
  year,
  claim: halfDays(0, 100),
  // Die App lässt leere Angaben weg
  carry: halfDays(-100, 200).nullish().transform((v) => v ?? null),
  days: z.array(z.number().int().min(1).max(7)).min(1, "Mindestens ein Arbeitstag ist nötig").max(7),
  daysFrom: day,
  entryDate: day.nullish().transform((v) => v ?? null),
  exitDate: day.nullish().transform((v) => v ?? null),
  correction: halfDays(-100, 100).default(0),
  reason: text(300),
});

const blockBody = z.object({
  id: requestId,
  kind: z.enum(["ferien", "sperre"]),
  name: z.string().trim().min(1, "Bitte einen Namen eintragen").max(100),
  from: day,
  to: day,
}).refine((b) => b.to >= b.from, "Das Ende liegt vor dem Anfang")
  .refine((b) => Date.parse(b.to) - Date.parse(b.from) < 366 * DAY, "Höchstens ein Jahr am Stück");

/** Urlaub und freie Tage: beantragen, entscheiden, Konten, Kalender und Regeln */
export function leaveRoutes(app: FastifyInstance, db: Db, opts: { news: News; calendar: CalendarProvider | null; leaveCalendar: LeaveCalendar }) {
  const { news, leaveCalendar } = opts;

  /** Eigenes Konto und eigene Anträge */
  app.get("/leave", async (req) => overview(db, req.user.id, yearQuery(req.query)));

  /** Rechte und Zahl der Anträge, die auf mich warten */
  app.get("/leave/pending", async (req) => ({
    canApprove: approvesLeave(req.user),
    canApproveTimeOff: approvesTimeOff(req.user),
    canManage: managesLeave(req.user),
    canEditRules: req.user.role === "admin",
    count: (await openLeaveFor(db, req.user)).length,
  }));

  /** Was würde der Antrag kosten, und was spricht dagegen? */
  app.post("/leave/check", async (req) => {
    const { id: _, userId, ...b } = requestBody.parse(req.body);
    const manages = managesLeave(req.user);
    if (userId && !manages) throw new LeaveError(403, "Keine Berechtigung");
    return checkRequest(db, userId ?? req.user.id, b, manages);
  });

  app.post("/leave", async (req, reply) => {
    const { id, ...sent } = requestBody.parse(req.body);
    const { userId, ...b } = sent;
    refuseChanged(id, sent);
    const { request: r, repeated } = await createRequest(db, req.user, b, userId ?? undefined, id);
    if (repeated) return reply.code(201).send(r);
    rememberSaved(id, sent);
    if (r.status === "offen") news.leaveRequest(r, req.user.id);
    else {
      news.leaveDecided(r, "Freie Tage nachgetragen", req.user.id);
      leaveCalendar.changed(r.id);
    }
    return reply.code(201).send(r);
  });

  app.post<{ Params: { id: string } }>("/leave/requests/:id/withdraw", async (req) => {
    const r = await withdraw(db, req.user, req.params.id);
    news.requestsChanged();
    return r;
  });

  app.post<{ Params: { id: string } }>("/leave/requests/:id/cancel", async (req) => {
    const r = await requestCancel(db, req.user, req.params.id);
    news.leaveRequest(r, req.user.id);
    return r;
  });

  app.get("/leave/requests", { preHandler: need(approvesTimeOff) }, async (req) => requestsFor(db, req.user));

  app.get<{ Params: { id: string } }>("/leave/requests/:id", async (req) => {
    const detail = await requestDetail(db, req.user, req.params.id);
    const planning = detail.mayDecide && detail.request.status === "offen" ? await plannedEvents(detail.request) : { events: [], eventsNote: null };
    return { ...detail, ...planning };
  });

  app.post<{ Params: { id: string } }>("/leave/requests/:id/decision", { preHandler: need(approvesTimeOff) }, async (req) => {
    const b = z.object({ status: z.enum(["genehmigt", "abgelehnt", "storniert"]), reason: text(500), version: z.number().int() }).parse(req.body);
    const { before, after } = await decideRequest(db, req.user, req.params.id, b);
    leaveCalendar.changed(after.id);
    news.leaveDecided(after, before.cancelRequested && b.status === "abgelehnt" ? "Stornierung abgelehnt" : `Antrag ${b.status}`, req.user.id);
    return after;
  });

  /** Termine, für die der Mitarbeiter in dieser Zeit eingeplant ist */
  async function plannedEvents(r: LeaveRow): Promise<{ events: Pick<CalendarEvent, "id" | "title" | "start" | "end" | "allDay" | "location">[]; eventsNote: string | null }> {
    if (!opts.calendar) return { events: [], eventsNote: "Der Kalender ist nicht eingerichtet. Termine wurden nicht geprüft." };
    const u = (await db.query(
      `SELECT id, hiw_kategorie AS "hiwKategorie", hiw_kategorie_name AS "hiwKategorieName" FROM users WHERE id = $1`, [r.userId])).rows[0];
    try {
      const events = (await opts.calendar.list(new Date(`${r.from}T00:00:00+01:00`), new Date(`${addDays(r.to, 1)}T00:00:00+01:00`)))
        .filter((e) => {
          const [first, last] = daysOf(e);
          return isOwnEvent(e, u) && first! <= r.to && last! >= r.from;
        })
        .map(({ id, title, start, end, allDay, location }) => ({ id, title, start, end, allDay, location }));
      const late = Date.parse(r.to) > Date.now() + HIW_DAYS * DAY;
      return { events, eventsNote: late ? `Termine aus HIW sind erst ${HIW_DAYS} Tage vorher bekannt.` : null };
    } catch (e) {
      app.log.warn(`Termine zum Antrag ${r.id} nicht geladen: ${(e as Error).message}`);
      return { events: [], eventsNote: "Der Kalender ist gerade nicht erreichbar. Termine wurden nicht geprüft." };
    }
  }

  // Konten
  app.get("/leave/accounts", { preHandler: need(managesLeave) }, async (req) => accountRows(db, yearQuery(req.query)));
  app.get<{ Params: { userId: string } }>("/leave/accounts/:userId", { preHandler: need(managesLeave) }, async (req) =>
    accountDetail(db, req.params.userId, yearQuery(req.query)));
  app.put<{ Params: { userId: string } }>("/leave/accounts/:userId", { preHandler: need(managesLeave) }, async (req) => {
    const { id, ...b } = accountBody.parse(req.body);
    const correction = { year: b.year, days: b.correction, reason: b.reason };
    refuseChanged(id, correction);
    await saveAccount(db, req.user, req.params.userId, b, id);
    if (b.correction) rememberSaved(id, correction);
    return accountDetail(db, req.params.userId, b.year);
  });

  /** Wer ist wann nicht da, dazu Feiertage, Betriebsferien und Sperrzeiten */
  app.get("/leave/calendar", async (req) => {
    const { from, to } = z.object({ from: day, to: day }).refine((b) => b.to >= b.from && Date.parse(b.to) - Date.parse(b.from) <= 400 * DAY, "Ungültiger Zeitraum")
      .parse(req.query);
    const days = [];
    for (let y = yearOf(from); y <= yearOf(to); y++) days.push(...holidays(y));
    return {
      absences: await absences(db, req.user, from, to),
      blocks: (await blocksOf(db)).filter((b) => b.from <= to && b.to >= from),
      holidays: days.filter(([d]) => d >= from && d <= to).map(([date, name]) => ({ date, name })).sort((a, b) => a.date.localeCompare(b.date)),
    };
  });

  // Regeln (nur Chef)
  const chef = need((u) => u.role === "admin");
  const rules = async (y: number) => ({
    blocks: (await blocksOf(db)).filter((b) => yearOf(b.to) >= y),
    holidays: [...holidays(y)].map(([date, name]) => ({ date, name })).sort((a, b) => a.date.localeCompare(b.date)),
    log: await rulesLog(db),
  });
  app.get("/leave/rules", { preHandler: chef }, async (req) => rules(yearQuery(req.query)));
  app.post("/leave/blocks", { preHandler: chef }, async (req, reply) => {
    const { id, ...b } = blockBody.parse(req.body);
    refuseChanged(id, b);
    await addBlock(db, req.user, b, id);
    rememberSaved(id, b);
    return reply.code(201).send(await rules(thisYear()));
  });
  app.delete<{ Params: { id: string } }>("/leave/blocks/:id", { preHandler: chef }, async (req) => {
    await removeBlock(db, req.user, req.params.id);
    return rules(thisYear());
  });
}
