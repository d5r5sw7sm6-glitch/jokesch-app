import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import type { CalendarEvent, CalendarProvider } from "../calendar.js";

const DAY = 24 * 60 * 60 * 1000;

/** Google-Termin-IDs: Kleinbuchstaben/Ziffern, bei Serienterminen mit „_Datum“ dahinter */
const eventId = z.string().regex(/^[A-Za-z0-9_-]{1,1024}$/, "Ungültige Termin-ID");

const isoDate = z.string().refine((s) => !Number.isNaN(Date.parse(s)), "Ungültiges Datum");

const fields = {
  title: z.string().trim().min(1, "Bitte einen Titel angeben").max(500),
  start: isoDate,
  end: isoDate,
  allDay: z.boolean().optional(),
  location: z.string().trim().max(500).nullish(),
  description: z.string().max(8000).nullish(),
};

const endAfterStart = (b: { start?: string; end?: string; allDay?: boolean }) =>
  b.start === undefined || b.end === undefined ||
  (b.allDay ? b.end.slice(0, 10) > b.start.slice(0, 10) : Date.parse(b.end) > Date.parse(b.start));
const endMsg = { message: "Das Ende muss nach dem Beginn liegen", path: ["end"] };

const createBody = z.object(fields).refine(endAfterStart, endMsg);
const updateBody = z
  .object(fields)
  .partial()
  .refine((b) => (b.start === undefined) === (b.end === undefined), {
    message: "Beginn und Ende nur zusammen ändern",
    path: ["end"],
  })
  .refine(endAfterStart, endMsg);

const range = z.object({ from: isoDate.optional(), to: isoDate.optional() });

/**
 * Wer darf einen Termin ändern oder löschen?
 * Admins und Projektleiter alles, Mitarbeiter nur Termine, die sie selbst in der App angelegt haben.
 * Termine aus HIW oder direkt aus Google haben keinen App-Ersteller, also nur Admins und Projektleiter.
 */
function mayEdit(req: FastifyRequest, e: CalendarEvent) {
  if (req.user.role === "admin" || req.user.role === "projektleiter") return true;
  return e.createdById === req.user.id;
}

export function calendarRoutes(app: FastifyInstance, calendar: CalendarProvider | null) {
  // Wird in einem eigenen Plugin-Bereich registriert, der Hook gilt also nur für die Kalender-Routen
  app.addHook("preHandler", async (_req, reply) => {
    if (!calendar) {
      return reply.code(503).send({ error: "Der Google-Kalender ist auf dem Server noch nicht eingerichtet." });
    }
  });
  const cal = () => calendar!;

  /** Termine im Zeitraum (Standard: ab gestern bis 60 Tage voraus, höchstens 400 Tage am Stück) */
  app.get("/calendar/events", async (req, reply) => {
    const q = range.parse(req.query);
    const from = q.from ? new Date(q.from) : new Date(Date.now() - DAY);
    const to = q.to ? new Date(q.to) : new Date(from.getTime() + 61 * DAY);
    if (to <= from) return reply.code(400).send({ error: "„to“ muss nach „from“ liegen" });
    if (to.getTime() - from.getTime() > 400 * DAY) return reply.code(400).send({ error: "Zeitraum zu groß (max. 400 Tage)" });
    return (await cal().list(from, to)).map((e) => ({ ...e, editable: mayEdit(req, e) }));
  });

  app.post("/calendar/events", async (req, reply) => {
    const b = createBody.parse(req.body);
    const e = await cal().create(b, { id: req.user.id, name: req.user.displayName });
    return reply.code(201).send({ ...e, editable: true });
  });

  app.patch<{ Params: { id: string } }>("/calendar/events/:id", async (req, reply) => {
    const id = eventId.parse(req.params.id);
    const b = updateBody.parse(req.body);
    const existing = await cal().get(id);
    if (!existing) return reply.code(404).send({ error: "Termin nicht gefunden" });
    if (!mayEdit(req, existing)) return reply.code(403).send({ error: "Diesen Termin darfst du nicht ändern" });
    // Ganztägig bleibt ganztägig, solange nichts anderes geschickt wird
    const e = await cal().update(id, { ...b, allDay: b.allDay ?? existing.allDay });
    return { ...e, editable: true };
  });

  app.delete<{ Params: { id: string } }>("/calendar/events/:id", async (req, reply) => {
    const id = eventId.parse(req.params.id);
    const existing = await cal().get(id);
    if (!existing) return reply.code(404).send({ error: "Termin nicht gefunden" });
    if (!mayEdit(req, existing)) return reply.code(403).send({ error: "Diesen Termin darfst du nicht löschen" });
    await cal().remove(id);
    return { ok: true };
  });
}
