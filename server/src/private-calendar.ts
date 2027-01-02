import { CalendarError, TIME_ZONE, type CalendarEvent, type CalendarProvider } from "./calendar.js";
import { forgetEvent, rememberEvent } from "./calendar-watch.js";
import type { Db } from "./db.js";
import { daysOf } from "./leave-calendar.js";

/** Mehr erfährt niemand über einen privaten Termin */
export const PRIVATE_TITLE = "Termin privat";

const DAY = 86_400_000;

/** Eine belegte Zeit; ganztägig als Datum, das Ende ist dann der Tag nach dem letzten */
export interface Block {
  start: string;
  end: string;
  allDay: boolean;
}

export interface PrivateCalendarStatus {
  /** Gerät, das die Zeiten überträgt; null = ausgeschaltet */
  device: string | null;
  deviceName: string | null;
  syncedAt: Date | null;
  /** Kommende geblockte Zeiten */
  count: number;
}

interface Row extends Block {
  id: string;
  userId: string;
  userName: string;
  removed: boolean;
  eventId: string | null;
  endsAt: Date;
  nr: number | null;
  category: string | null;
  color: string | null;
}

function sameTimes(e: CalendarEvent, r: Row) {
  if (e.allDay !== r.allDay) return false;
  if (!r.allDay) return Date.parse(e.start) === Date.parse(r.start) && Date.parse(e.end) === Date.parse(r.end);
  const [first, last] = daysOf(e);
  const [from, to] = daysOf(r);
  return first === from && last === to;
}

/**
 * Private Termine als geblockte Zeiten im gemeinsamen Kalender. Maßgeblich ist der private Kalender: Wird eine Zeit
 * im Firmenkalender gelöscht oder verschoben, stellt die nächste Prüfung sie wieder her. Neue Einträge werden niemandem gemeldet.
 */
export class PrivateCalendars {
  private queue: Promise<void> = Promise.resolve();

  constructor(private db: Db, private calendar: CalendarProvider | null, private log: (m: string) => void = console.error) {}

  async status(userId: string): Promise<PrivateCalendarStatus> {
    const [device, blocks] = await Promise.all([
      this.db.query(`SELECT device_id AS device, device_name AS "deviceName", synced_at AS "syncedAt" FROM private_calendars WHERE user_id = $1`, [userId]),
      this.db.query("SELECT count(*)::int AS count FROM private_blocks WHERE user_id = $1 AND NOT removed AND ends_at > now()", [userId]),
    ]);
    return { device: null, deviceName: null, syncedAt: null, ...device.rows[0], count: blocks.rows[0].count };
  }

  /**
   * Ersetzt alle kommenden Zeiten; vergangene bleiben stehen. false = dieses Gerät ist nicht (mehr) zuständig,
   * mit `takeOver` übernimmt es.
   */
  async replace(userId: string, device: { id: string; name: string; takeOver: boolean }, blocks: Block[]): Promise<boolean> {
    const c = await this.db.connect();
    try {
      await c.query("BEGIN");
      const mine = await c.query(
        device.takeOver
          ? `INSERT INTO private_calendars (user_id, device_id, device_name) VALUES ($1, $2, $3)
             ON CONFLICT (user_id) DO UPDATE SET device_id = EXCLUDED.device_id, device_name = EXCLUDED.device_name, synced_at = now()`
          : "UPDATE private_calendars SET device_name = $3, synced_at = now() WHERE user_id = $1 AND device_id = $2",
        [userId, device.id, device.name]);
      if (!mine.rowCount) {
        await c.query("ROLLBACK");
        return false;
      }
      await c.query("UPDATE private_blocks SET removed = true WHERE user_id = $1 AND ends_at > now()", [userId]);
      await c.query(
        `INSERT INTO private_blocks (user_id, starts, ends, all_day, ends_at)
         SELECT DISTINCT $1::uuid, w.starts, w.ends, w.all_day, w.ends_at FROM (
           SELECT starts, ends, all_day, CASE WHEN all_day THEN ends::timestamp AT TIME ZONE '${TIME_ZONE}' ELSE ends::timestamptz END AS ends_at
           FROM unnest($2::text[], $3::text[], $4::boolean[]) AS b(starts, ends, all_day)) w
         WHERE w.ends_at > now()
         ON CONFLICT (user_id, starts, ends, all_day) DO UPDATE SET removed = false`,
        [userId, ...columns(blocks)]);
      await c.query("COMMIT");
    } catch (e) {
      await c.query("ROLLBACK");
      throw e;
    } finally {
      c.release();
    }
    void this.run(userId);
    return true;
  }

  /** Ausschalten: alle geblockten Zeiten verschwinden wieder aus dem Firmenkalender, auch vergangene */
  async stop(userId: string) {
    await this.db.query("DELETE FROM private_calendars WHERE user_id = $1", [userId]);
    await this.db.query("UPDATE private_blocks SET removed = true WHERE user_id = $1", [userId]);
    void this.run(userId);
  }

  /** Verpasstes nachholen und im Firmenkalender Gelöschtes oder Verschobenes wiederherstellen */
  checkAll() {
    return this.run(null);
  }

  /** Wartet auf alles, was noch läuft (für die Tests) */
  idle() {
    return this.queue;
  }

  /** Nacheinander, sonst könnte dieselbe Zeit zwei Termine bekommen. Ohne Benutzer: alle, mit Prüfung der vorhandenen Termine */
  private run(userId: string | null) {
    const { calendar } = this;
    if (!calendar) return this.queue;
    this.queue = this.queue.then(async () => {
      // Von gesperrten Mitarbeitern bleibt nichts stehen
      const rows = (await this.db.query<Row>(
        `SELECT b.id, b.user_id AS "userId", u.display_name AS "userName", b.starts AS start, b.ends AS "end", b.all_day AS "allDay",
           b.ends_at AS "endsAt", b.removed OR NOT u.active AS removed, b.calendar_event_id AS "eventId",
           u.hiw_kategorie AS nr, u.hiw_kategorie_name AS category, u.hiw_kategorie_farbe AS color
         FROM private_blocks b JOIN users u ON u.id = b.user_id
         WHERE (b.removed OR b.ends_at > now()) AND ($1::uuid IS NULL OR b.user_id = $1) ORDER BY b.ends_at`, [userId])).rows;
      const kept = rows.filter((r) => !r.removed && r.eventId);
      const present = userId === null && kept.length
        ? new Map((await calendar.list(new Date(), new Date(Math.max(...kept.map((r) => r.endsAt.getTime())) + DAY))).map((e) => [e.id, e]))
        : null;
      for (const r of rows) {
        await this.sync(calendar, r, present).catch((e: Error) => this.log(`Private Zeit nicht im Kalender (${r.id}): ${e.message}`));
      }
    }).catch((e: Error) => this.log(`Private Zeiten nicht im Kalender: ${e.message}`));
    return this.queue;
  }

  private async sync(calendar: CalendarProvider, r: Row, present: Map<string, CalendarEvent> | null) {
    const save = (eventId: string | null) => this.db.query("UPDATE private_blocks SET calendar_event_id = $2 WHERE id = $1", [r.id, eventId]);
    if (r.removed) {
      if (r.eventId) {
        await calendar.remove(r.eventId).catch((e) => {
          // schon von Hand gelöscht
          if (!(e instanceof CalendarError && e.status === 404)) throw e;
        });
        await forgetEvent(this.db, r.eventId);
        await save(null);
      }
      // Kam die Zeit inzwischen wieder dazu, bleibt die Zeile und der nächste Durchlauf trägt sie neu ein
      await this.db.query("DELETE FROM private_blocks WHERE id = $1 AND removed", [r.id]);
      return;
    }
    const times = { start: r.start, end: r.end, allDay: r.allDay };
    if (r.eventId) {
      if (!present) return;
      const existing = present.get(r.eventId) ?? await calendar.get(r.eventId);
      if (existing && sameTimes(existing, r)) return;
      // Zwischen ganztägig und Uhrzeit lässt sich ein Termin nicht sauber umstellen, dann lieber neu
      if (existing && existing.allDay === r.allDay) {
        await rememberEvent(this.db, await calendar.update(r.eventId, times));
        return;
      }
      if (existing) await calendar.remove(r.eventId);
      await forgetEvent(this.db, r.eventId);
      await save(null);
    }
    const created = await calendar.create(
      r.nr !== null && r.category
        ? { ...times, title: PRIVATE_TITLE, hiwKategorie: { nr: r.nr, name: r.category, color: r.color } }
        : { ...times, title: `${r.userName}: ${PRIVATE_TITLE}` },
      { id: r.userId, name: r.userName });
    await save(created.id);
    await rememberEvent(this.db, created);
  }
}

const columns = (blocks: Block[]) => [blocks.map((b) => b.start), blocks.map((b) => b.end), blocks.map((b) => b.allDay)];
