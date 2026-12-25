import { TIME_ZONE, type CalendarEvent, type CalendarProvider, type EventInput } from "./calendar.js";
import { forgetEvent, rememberEvent } from "./calendar-watch.js";
import type { Db } from "./db.js";
import { addDays, type LeaveKind, type LeavePeriod } from "./leave-days.js";
import { berlinDay } from "./overtime.js";

interface Row extends LeavePeriod {
  id: string;
  userId: string;
  userName: string;
  kind: LeaveKind;
  approved: boolean;
  eventId: string | null;
  nr: number | null;
  category: string | null;
  color: string | null;
}

/** „Urlaub, vormittags“; HIW zeigt höchstens 40 Zeichen. Andere Gründe als Urlaub gehen nicht alle etwas an. */
export function eventTitle(r: LeavePeriod & { kind: LeaveKind }) {
  const what = r.kind === "urlaub" ? "Urlaub" : "abwesend";
  if (r.portion === "vormittag") return `${what}, vormittags`;
  if (r.portion === "nachmittag") return `${what}, nachmittags`;
  if (r.portion === "stunden") return `${what}, ${String(r.minutes! / 60).replace(".", ",")} Std.`;
  const parts = [r.firstHalf ? "ab mittags" : "", r.lastHalf ? "bis mittags" : ""].filter(Boolean);
  return parts.length ? `${what}, ${parts.join(" ")}` : what;
}

/** Erster und letzter Tag eines Termins, auch wenn ihn jemand auf Uhrzeiten geändert hat */
export function daysOf(e: Pick<CalendarEvent, "start" | "end" | "allDay">) {
  if (e.allDay) return [e.start.slice(0, 10), addDays(e.end.slice(0, 10), -1)];
  const day = (ms: number) => new Intl.DateTimeFormat("sv-SE", { timeZone: TIME_ZONE }).format(ms);
  return [day(Date.parse(e.start)), day(Date.parse(e.end) - 1)];
}

/**
 * Genehmigte freie Tage als ganztägige Termine im gemeinsamen Kalender. Maßgeblich ist die App: Wird der Termin dort
 * gelöscht oder verschoben, stellt die nächste Prüfung ihn wieder her. Neue Einträge werden nicht allen gemeldet.
 */
export class LeaveCalendar {
  private queue: Promise<void> = Promise.resolve();

  constructor(private db: Db, private calendar: CalendarProvider | null, private log: (m: string) => void = console.error) {}

  /** Nach einer Entscheidung im Hintergrund; klappt es nicht, holt es die stündliche Prüfung nach */
  changed(id: string) {
    void this.run("r.id = $1", [id], false);
  }

  checkAll() {
    return this.run("(r.status = 'genehmigt' AND r.to_date >= $1) OR (r.status <> 'genehmigt' AND r.calendar_event_id IS NOT NULL)",
      [berlinDay(new Date())], true);
  }

  /** Wartet auf alles, was noch läuft (für die Tests) */
  idle() {
    return this.queue;
  }

  /** Nacheinander, sonst könnte derselbe Antrag zwei Termine bekommen */
  private run(where: string, params: unknown[], verify: boolean) {
    const { calendar } = this;
    if (!calendar) return this.queue;
    this.queue = this.queue.then(async () => {
      const rows = (await this.db.query<Row>(
        `SELECT r.id, r.user_id AS "userId", u.display_name AS "userName", r.kind, to_char(r.from_date, 'YYYY-MM-DD') AS "from",
           to_char(r.to_date, 'YYYY-MM-DD') AS "to", r.portion, r.minutes, r.first_half AS "firstHalf", r.last_half AS "lastHalf",
           r.status = 'genehmigt' AS approved, r.calendar_event_id AS "eventId", u.hiw_kategorie AS nr,
           u.hiw_kategorie_name AS category, u.hiw_kategorie_farbe AS color
         FROM leave_requests r JOIN users u ON u.id = r.user_id WHERE ${where}`, params)).rows;
      for (const r of rows) {
        await this.sync(calendar, r, verify).catch((e: Error) => this.log(`Freie Tage nicht im Kalender (${r.id}): ${e.message}`));
      }
    }).catch((e: Error) => this.log(`Freie Tage nicht im Kalender: ${e.message}`));
    return this.queue;
  }

  private async sync(calendar: CalendarProvider, r: Row, verify: boolean) {
    const save = (eventId: string | null) => this.db.query("UPDATE leave_requests SET calendar_event_id = $2 WHERE id = $1", [r.id, eventId]);
    if (!r.approved) {
      if (!r.eventId) return;
      if (await calendar.get(r.eventId)) await calendar.remove(r.eventId);
      await forgetEvent(this.db, r.eventId);
      await save(null);
      return;
    }
    // Nachgetragenes und Vergangenes braucht keinen Termin mehr
    if (r.to < berlinDay(new Date())) return;
    const times = { start: r.from, end: addDays(r.to, 1), allDay: true };
    if (r.eventId) {
      if (!verify) return;
      const existing = await calendar.get(r.eventId);
      if (existing) {
        const [first, last] = daysOf(existing);
        if (first !== r.from || last !== r.to) await rememberEvent(this.db, await calendar.update(r.eventId, times));
        return;
      }
      await forgetEvent(this.db, r.eventId);
    }
    const title = eventTitle(r);
    const input: EventInput = r.nr !== null && r.category
      ? { ...times, title, hiwKategorie: { nr: r.nr, name: r.category, color: r.color } }
      : { ...times, title: `${r.userName}: ${title}` };
    const created = await calendar.create({ ...input, description: "Eingetragen in der Jokesch-App unter „Urlaub“." }, { id: r.userId, name: r.userName });
    await save(created.id);
    await rememberEvent(this.db, created);
  }
}
