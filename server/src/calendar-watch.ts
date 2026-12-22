import type { CalendarEvent, CalendarProvider } from "./calendar.js";
import type { Db } from "./db.js";

const DAY = 86_400_000;
/** So weit voraus werden Termine auf Änderungen geprüft */
const WINDOW_DAYS = 60;

/** „[Name]“ am Titelanfang: so schreibt der Abgleich den Mitarbeiter aus HIW in den Titel */
export const HIW_PREFIX = /^\s*\[([^\]]+)\]/;

export interface EventChange {
  type: "neu" | "geaendert" | "abgesagt";
  event: CalendarEvent;
  before?: CalendarEvent;
}

/** Hat sich etwas geändert, das man im Kalender sieht? (Der HIW-Abgleich ergänzt auch unsichtbare Felder.) */
export function differs(a: CalendarEvent, b: CalendarEvent) {
  return a.title !== b.title || a.allDay !== b.allDay || (a.location ?? "") !== (b.location ?? "")
    || Date.parse(a.start) !== Date.parse(b.start) || Date.parse(a.end) !== Date.parse(b.end);
}

/** In der App gespeichert: Stand merken, damit die nächste Prüfung ihn nicht noch einmal meldet */
export async function rememberEvent(db: Db, e: CalendarEvent) {
  await db.query(
    `INSERT INTO calendar_seen (event_id, event) VALUES ($1, $2)
     ON CONFLICT (event_id) DO UPDATE SET event = EXCLUDED.event, updated_at = now()`, [e.id, JSON.stringify(e)]);
}

export async function forgetEvent(db: Db, id: string) {
  await db.query("DELETE FROM calendar_seen WHERE event_id = $1", [id]);
}

/**
 * Vergleicht den Kalender mit dem zuletzt gesehenen Stand und liefert neue, geänderte und abgesagte Termine.
 * So fallen auch Änderungen auf, die aus HIW oder direkt aus Google kommen. Beim ersten Mal nur merken.
 */
export async function checkCalendar(db: Db, calendar: CalendarProvider): Promise<EventChange[]> {
  const started = (await db.query("SELECT now() AS now")).rows[0].now as Date;
  const until = new Date(started.getTime() + WINDOW_DAYS * DAY);
  const known = (await db.query("SELECT seen_until FROM calendar_watch")).rows[0]?.seen_until as Date | undefined;
  const events = await calendar.list(started, until);
  // Was seit Beginn der Prüfung in der App gespeichert wurde, ist neuer als unsere Liste
  const seen = new Map((await db.query<{ id: string; event: CalendarEvent; fresh: boolean }>(
    `SELECT event_id AS id, event, updated_at >= $1 AS fresh FROM calendar_seen`, [started])).rows.map((r) => [r.id, r]));

  const changes: EventChange[] = [];
  const listed = new Set(events.map((e) => e.id));
  // Nicht mehr in der Liste: abgesagt oder nur aus dem Zeitraum verschoben? (vor dem Speichern, falls Google ausfällt)
  for (const { id, event: before, fresh } of seen.values()) {
    if (fresh || listed.has(id) || new Date(before.end) <= started || new Date(before.start) >= until) continue;
    const event = await calendar.get(id);
    if (!event) changes.push({ type: "abgesagt", event: before });
    else if (differs(before, event)) changes.push({ type: "geaendert", event, before });
  }
  for (const event of events) {
    const old = seen.get(event.id);
    if (!old) changes.push({ type: "neu", event });
    else if (!old.fresh && differs(old.event, event)) changes.push({ type: "geaendert", event, before: old.event });
  }

  for (const { type, event } of changes) {
    if (type === "abgesagt") await forgetEvent(db, event.id);
    else await rememberEvent(db, event);
  }
  await db.query(
    `INSERT INTO calendar_watch (seen_until) VALUES ($1) ON CONFLICT (only_row) DO UPDATE SET seen_until = EXCLUDED.seen_until`, [until]);
  await db.query("DELETE FROM calendar_seen WHERE (event->>'end')::timestamptz < now() - interval '2 days'");
  if (!known) return [];
  // Termine, die nur durch den fortschreitenden Tag in den Zeitraum rutschen, sind nicht neu
  return changes.filter((c) => c.type !== "neu" || new Date(c.event.start) < known);
}
