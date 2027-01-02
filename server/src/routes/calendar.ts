import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import { editsCalendar } from "../auth.js";
import { CalendarError, googleEventId, stripPrefix, type CalendarEvent, type CalendarProvider } from "../calendar.js";
import { differs, forgetEvent, rememberEvent, type EventChange } from "../calendar-watch.js";
import type { Db } from "../db.js";
import { googleColorHex, type HiwCategory, type HiwCategoryCache } from "../hiw.js";
import type { News } from "../news.js";
import { refuseChanged, rememberSaved, requestId } from "../repeats.js";

const DAY = 24 * 60 * 60 * 1000;

/** Die Suche reicht zwei Jahre zurück und ein Jahr voraus. */
const SEARCH_BACK = 2 * 365 * DAY;
const SEARCH_AHEAD = 365 * DAY;
/** Höchstens so viele Treffer je Richtung (kommende und vergangene) */
const SEARCH_LIMIT = 100;
/** So lange gilt die geladene Terminliste beim Tippen weiter */
const SEARCH_CACHE_MS = 60_000;

/** Für die Suche: Groß-/Kleinschreibung und Akzente zählen nicht („muller“ findet „Müller“) */
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase().replace(/ß/g, "ss");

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
  /** HIW-Unterkategorie (Farbe in HIW); null = keine. Fehlt beim Anlegen: die des Benutzers. */
  hiwKategorie: z.number().int().positive().nullable().optional(),
};

const endAfterStart = (b: { start?: string; end?: string; allDay?: boolean }) =>
  b.start === undefined || b.end === undefined ||
  (b.allDay ? b.end.slice(0, 10) > b.start.slice(0, 10) : Date.parse(b.end) > Date.parse(b.start));
const endMsg = { message: "Das Ende muss nach dem Beginn liegen", path: ["end"] };

const createBody = z.object({ id: requestId, ...fields }).refine(endAfterStart, endMsg);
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
 * Admins, Projektleiter und Werkstattleiter mit diesem Recht alles, sonst nur Termine, die sie selbst in der App angelegt haben.
 * Termine aus HIW oder direkt aus Google haben keinen App-Ersteller, also nur mit diesem Recht.
 */
function mayEdit(req: FastifyRequest, e: CalendarEvent) {
  return editsCalendar(req.user) || e.createdById === req.user.id;
}

/** Unterkategorie zur Nummer: die eigene ohne Abfrage, sonst aus HIW (zwischengespeichert) */
async function category(req: FastifyRequest, nr: number | null, categories: HiwCategoryCache): Promise<HiwCategory | null> {
  if (nr === null) return null;
  const u = req.user;
  if (u.hiwKategorie === nr && u.hiwKategorieName) return { nr, name: u.hiwKategorieName, color: u.hiwKategorieFarbe };
  const found = await categories.find(nr);
  if (!found) throw Object.assign(new Error("Diese HIW-Farbe gibt es nicht (mehr)"), { statusCode: 400 });
  return found;
}

/** „[Name]“ am Titelanfang (so schreibt der Abgleich die HIW-Unterkategorie in den Titel) */
const prefixName = (title: string) => title.match(/^\s*\[([^\]]+)\]/)?.[1]?.trim().toLowerCase();

/**
 * Anzeigefarbe für die App: Farbe der HIW-Unterkategorie (über die Nummer oder „[Name]“ im Titel),
 * sonst die Google-Terminfarbe, sonst null (App-Standard).
 */
async function colorizer(categories: HiwCategoryCache) {
  // HIW nicht erreichbar: dann eben nur Google-Farben
  const list = categories.available ? await categories.list().catch(() => [] as HiwCategory[]) : [];
  const byNr = new Map(list.map((c) => [c.nr, c.color]));
  const byName = new Map(list.map((c) => [c.name.toLowerCase(), c.color]));
  return (e: CalendarEvent): CalendarEvent => {
    const name = prefixName(e.title);
    const color = (e.hiwKategorie !== null ? byNr.get(e.hiwKategorie) : undefined)
      ?? (name ? byName.get(name) : undefined)
      ?? googleColorHex(e.colorId);
    return { ...e, color: color ?? null };
  };
}

export function calendarRoutes(app: FastifyInstance, calendar: CalendarProvider | null, categories: HiwCategoryCache, db: Db, news: News) {
  // Wird in einem eigenen Plugin-Bereich registriert, der Hook gilt also nur für die Kalender-Routen
  app.addHook("preHandler", async (_req, reply) => {
    if (!calendar) {
      return reply.code(503).send({ error: "Der Google-Kalender ist auf dem Server noch nicht eingerichtet." });
    }
  });
  const cal = () => calendar!;

  let searchable: { until: number; events: Promise<CalendarEvent[]> } | null = null;
  /** Alle Termine im Suchzeitraum. Google selbst findet nur ganze Wörter, deshalb wird hier gesucht. */
  function searchableEvents() {
    const now = Date.now();
    if (!searchable || searchable.until < now) {
      const entry = { until: now + SEARCH_CACHE_MS, events: cal().list(new Date(now - SEARCH_BACK), new Date(now + SEARCH_AHEAD)) };
      searchable = entry;
      entry.events.catch(() => { if (searchable === entry) searchable = null; });
    }
    return searchable.events;
  }

  /** Stand merken und den anderen melden. Der Termin steht schon in Google, ein Fehler hier darf ihn nicht scheitern lassen. */
  async function announce(req: FastifyRequest, change: EventChange) {
    searchable = null;
    try {
      if (change.type === "abgesagt") await forgetEvent(db, change.event.id);
      else await rememberEvent(db, change.event);
    } catch (e) {
      req.log.error(e);
    }
    if (change.before && !differs(change.before, change.event)) return;
    // Nachträge zu vergangenen Terminen sind keine Neuigkeit
    if (Date.parse(change.event.end) > Date.now()) news.calendar([change], req.user.id);
  }

  /** Freie Tage und private Zeiten trägt die App selbst ein; ändern lassen sie sich nur dort, wo sie herkommen. Je Termin der Grund */
  async function locked(ids: string[]) {
    const r = await db.query<{ id: string; leave: boolean }>(
      `SELECT calendar_event_id AS id, true AS leave FROM leave_requests WHERE calendar_event_id = ANY($1)
       UNION ALL SELECT calendar_event_id, false FROM private_blocks WHERE calendar_event_id = ANY($1)`, [ids]);
    return new Map(r.rows.map((x) => [x.id, x.leave ? LEAVE_ONLY : PRIVATE_ONLY]));
  }
  const present = async (req: FastifyRequest, events: CalendarEvent[]) => {
    const [fixed, paint] = await Promise.all([locked(events.map((e) => e.id)), colorizer(categories)]);
    return events.map((e) => ({ ...paint(e), editable: mayEdit(req, e) && !fixed.has(e.id) }));
  };
  const LEAVE_ONLY = "Diese freien Tage lassen sich nur unter „Mehr“, „Urlaub“ ändern.";
  const PRIVATE_ONLY = "Private Termine lassen sich nur im privaten Kalender ändern.";

  /** Termine im Zeitraum (Standard: ab gestern bis 60 Tage voraus, höchstens 400 Tage am Stück) */
  app.get("/calendar/events", async (req, reply) => {
    const q = range.parse(req.query);
    const from = q.from ? new Date(q.from) : new Date(Date.now() - DAY);
    const to = q.to ? new Date(q.to) : new Date(from.getTime() + 61 * DAY);
    if (to <= from) return reply.code(400).send({ error: "„to“ muss nach „from“ liegen" });
    if (to.getTime() - from.getTime() > 400 * DAY) return reply.code(400).send({ error: "Zeitraum zu groß (max. 400 Tage)" });
    return present(req, await cal().list(from, to));
  });

  /**
   * Volltextsuche in Titel, Ort, Notiz (dort stehen Kunde und Kundennummer aus HIW) und Ersteller.
   * Alle Wörter müssen vorkommen. Erst kommende Termine (nächster zuerst), dann vergangene (neuester zuerst).
   */
  app.get("/calendar/search", async (req) => {
    const { q } = z.object({ q: z.string().trim().min(2, "Bitte mindestens 2 Zeichen eingeben").max(200) }).parse(req.query);
    const words = fold(q).split(/\s+/);
    const events = await searchableEvents();
    const hits = events.filter((e) => {
      const text = fold([e.title, e.location, e.description, e.createdBy].filter(Boolean).join("\n"));
      return words.every((w) => text.includes(w));
    }).sort((a, b) => Date.parse(a.start) - Date.parse(b.start));
    const now = Date.now();
    const coming = hits.filter((e) => Date.parse(e.end) > now).slice(0, SEARCH_LIMIT);
    const past = hits.filter((e) => Date.parse(e.end) <= now).reverse().slice(0, SEARCH_LIMIT);
    return present(req, [...coming, ...past]);
  });

  app.post("/calendar/events", async (req, reply) => {
    const { id: sentId, ...sent } = createBody.parse(req.body);
    refuseChanged(sentId, sent);
    const { hiwKategorie, ...b } = sent;
    const id = sentId && googleEventId(sentId);
    // Ohne Angabe bekommt der Termin automatisch die Farbe des Benutzers
    const nr = hiwKategorie === undefined ? req.user.hiwKategorie : hiwKategorie;
    const cat = await category(req, nr, categories);
    let e: CalendarEvent;
    try {
      e = await cal().create(
        { ...b, ...(cat || hiwKategorie === null ? { hiwKategorie: cat } : {}) },
        { id: req.user.id, name: req.user.displayName },
        id,
      );
    } catch (err) {
      if (!id || !(err instanceof CalendarError) || err.status !== 409) throw err;
      // Beim ersten Versuch schon gespeichert, nur die Antwort kam nicht an
      const saved = await cal().get(id);
      if (saved?.createdById !== req.user.id) {
        throw new CalendarError(409, "Der Termin wurde schon gespeichert und inzwischen gelöscht. Bitte neu anlegen.");
      }
      return reply.code(201).send((await present(req, [saved]))[0]);
    }
    rememberSaved(sentId, sent);
    await announce(req, { type: "neu", event: e });
    return reply.code(201).send({ ...(await colorizer(categories))(e), editable: true });
  });

  app.patch<{ Params: { id: string } }>("/calendar/events/:id", async (req, reply) => {
    const id = eventId.parse(req.params.id);
    const b = updateBody.parse(req.body);
    const existing = await cal().get(id);
    if (!existing) return reply.code(404).send({ error: "Termin nicht gefunden" });
    if (!mayEdit(req, existing)) return reply.code(403).send({ error: "Diesen Termin darfst du nicht ändern" });
    const reason = (await locked([id])).get(id);
    if (reason) return reply.code(409).send({ error: reason });
    const before = { ...existing };
    const { hiwKategorie, ...rest } = b;
    let change = {};
    if (existing.origin === "hiw" && hiwKategorie !== undefined && hiwKategorie !== existing.hiwKategorie) {
      return reply.code(400).send({ error: "Die Farbe von Terminen aus HIW bitte in HIW ändern" });
    }
    if (hiwKategorie !== undefined && existing.origin !== "hiw") {
      // Präfix „[Name]“ passend zur neuen Farbe: braucht den Titel, notfalls den bisherigen
      change = { hiwKategorie: await category(req, hiwKategorie, categories), title: rest.title ?? stripPrefix(existing.title) };
    }
    // Ganztägig bleibt ganztägig, solange nichts anderes geschickt wird
    const e = await cal().update(id, { ...rest, ...change, allDay: b.allDay ?? existing.allDay });
    await announce(req, { type: "geaendert", event: e, before });
    return { ...(await colorizer(categories))(e), editable: true };
  });

  app.delete<{ Params: { id: string } }>("/calendar/events/:id", async (req, reply) => {
    const id = eventId.parse(req.params.id);
    const existing = await cal().get(id);
    if (!existing) return reply.code(404).send({ error: "Termin nicht gefunden" });
    if (!mayEdit(req, existing)) return reply.code(403).send({ error: "Diesen Termin darfst du nicht löschen" });
    const reason = (await locked([id])).get(id);
    if (reason) return reply.code(409).send({ error: reason });
    await cal().remove(id);
    await announce(req, { type: "abgesagt", event: existing });
    return { ok: true };
  });
}
