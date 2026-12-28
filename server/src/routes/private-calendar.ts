import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { requireRight } from "../auth.js";
import type { PrivateCalendars } from "../private-calendar.js";

const day = z.string().regex(/^\d{4}-\d{2}-\d{2}$/, "Ungültiges Datum").refine((s) => !Number.isNaN(Date.parse(s)), "Ungültiges Datum");

/** Nur Zeiten: `strict` weist alles andere ab, damit nie versehentlich Titel oder Orte auf dem Server landen */
const block = z.union([
  z.object({ start: day, end: day, allDay: z.literal(true) }).strict(),
  z.object({ start: z.string().datetime({ offset: true }), end: z.string().datetime({ offset: true }), allDay: z.literal(false) }).strict()
    .transform((b) => ({ ...b, start: new Date(b.start).toISOString(), end: new Date(b.end).toISOString() })),
]).refine((b) => b.end > b.start, "Das Ende muss nach dem Beginn liegen");

const body = z.object({
  device: z.string().uuid(),
  deviceName: z.string().trim().min(1).max(100),
  takeOver: z.boolean().default(false),
  blocks: z.array(block).max(1000, "Zu viele Termine. Bitte weniger Kalender auswählen."),
}).strict();

/** Privater Kalender eines Admins als geblockte Zeiten im Firmenkalender (Mehr › Privater Kalender) */
export function privateCalendarRoutes(app: FastifyInstance, calendars: PrivateCalendars) {
  const preHandler = requireRight((u) => u.role === "admin");

  app.get("/calendar/private", { preHandler }, (req) => calendars.status(req.user.id));

  app.put("/calendar/private", { preHandler }, async (req, reply) => {
    const b = body.parse(req.body);
    if (!(await calendars.replace(req.user.id, { id: b.device, name: b.deviceName, takeOver: b.takeOver }, b.blocks))) {
      return reply.code(409).send({ error: "Private Termine werden inzwischen von einem anderen Gerät übertragen oder sind ausgeschaltet." });
    }
    return calendars.status(req.user.id);
  });

  app.delete("/calendar/private", { preHandler }, async (req) => {
    await calendars.stop(req.user.id);
    return calendars.status(req.user.id);
  });
}
