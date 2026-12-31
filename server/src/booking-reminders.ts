import type { FastifyBaseLogger } from "fastify";
import { type Booking, type Bookings, fromBookings, getSettings, noteFacts } from "./booking.js";
import { reminderMail, reviewMail } from "./booking-mail.js";
import { newToken, sha256 } from "./password.js";
import type { Db } from "./db.js";
import type { Mail, Mailer } from "./mail.js";

interface Context {
  db: Db;
  bookings: Pick<Bookings, "stillOn">;
  mailer: Mailer | null;
  publicUrl?: string;
}
type Log = Pick<FastifyBaseLogger, "error">;

/** Erinnerungen 24 Stunden vorher und Bitten um eine Bewertung 24 Stunden danach; jede geht nur einmal raus. */
export async function sendBookingMails(o: Context, log: Log) {
  const { db, mailer, publicUrl } = o;
  if (!mailer || !publicUrl) return;
  const s = await getSettings(db);

  // Wer erst kurz vorher bucht, hat die Bestätigung noch vor sich
  const soon: Booking[] = (await db.query(`${fromBookings} WHERE b.cancelled_at IS NULL AND b.reminded_at IS NULL AND b.place = ANY($1)
    AND b.starts_at > now() + interval '1 hour' AND b.starts_at <= now() + interval '24 hours' AND b.created_at < b.starts_at - interval '30 hours'`, [s.reminderPlaces])).rows;
  for (const b of soon) {
    await once(o, log, b, "reminded_at", async (now) => {
      // Vom Büro verschoben: Eine Erinnerung für heute oder in drei Tagen wäre falsch
      const hours = (now.startsAt.getTime() - Date.now()) / 3_600_000;
      if (hours < 1 || hours > 24) return undefined;
      const token = newToken();
      await db.query("UPDATE bookings SET reminder_token_hash = $2 WHERE id = $1", [b.id, sha256(token)]);
      return reminderMail(now, `${publicUrl}/termin/${token}`, noteFacts(s, b.place));
    });
  }

  const url = s.reviewUrl;
  if (!url) return;
  const past: Booking[] = (await db.query(`${fromBookings} WHERE b.cancelled_at IS NULL AND b.review_asked_at IS NULL AND b.review_ok AND b.place = ANY($1)
    AND b.ends_at <= now() - interval '24 hours' AND b.ends_at > now() - interval '3 days'`, [s.reviewPlaces])).rows;
  for (const b of past) {
    await once(o, log, b, "review_asked_at", async (now) => (now.endsAt.getTime() < Date.now() ? reviewMail(now, url) : undefined));
  }
}

/** Erst vermerken, dann senden: So geht nichts doppelt raus. Scheitert der Versand, ist die E-Mail beim nächsten Mal wieder dran. */
async function once(o: Context, log: Log, b: Booking, column: "reminded_at" | "review_asked_at", build: (now: Booking) => Promise<Mail | undefined>) {
  try {
    const now = await o.bookings.stillOn(b);
    const mail = now && await build(now);
    const claimed = await o.db.query(`UPDATE bookings SET ${column} = now() WHERE id = $1 AND ${column} IS NULL AND cancelled_at IS NULL`, [b.id]);
    if (!mail || !claimed.rowCount) return;
    try {
      await o.mailer!.send(mail);
    } catch (e) {
      await o.db.query(`UPDATE bookings SET ${column} = NULL WHERE id = $1`, [b.id]);
      throw e;
    }
  } catch (e) {
    log.error(`E-Mail rund um einen Termin nicht verschickt: ${(e as Error).message}`);
  }
}
