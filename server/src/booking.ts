import { stripPrefix, TIME_ZONE, type CalendarEvent, type CalendarProvider } from "./calendar.js";
import { HIW_PREFIX } from "./calendar-watch.js";
import { COMPANY } from "./company.js";
import type { Db } from "./db.js";
import { addDays, eachDay, holidayName } from "./leave-days.js";
import { isOwnEvent } from "./news.js";
import { berlinDay } from "./overtime.js";
import { newToken, sha256 } from "./password.js";

/** Online-Terminbuchung: freie Zeiten aus dem Firmenkalender, buchen und absagen. Siehe docs/terminbuchung.md. */

export const PARTS = ["vormittag", "nachmittag", "abend"] as const;
export type Part = (typeof PARTS)[number];
export const PLACES = ["showroom", "vorort", "telefon", "video"] as const;
export type Place = (typeof PLACES)[number];
/** Wochentag (1 = Montag … 7 = Sonntag) → Tageszeit → [von, bis] als „HH:MM“ */
export type Hours = Record<string, Partial<Record<Part, [string, string]>>>;

/** So lange nach dem Termin werden die Angaben des Kunden gelöscht */
export const KEEP_DAYS = 90;
/** Mehr offene Termine kann eine E-Mail-Adresse nicht belegen */
const MAX_OPEN = 3;
/** Buchungen und Anfragen in 24 Stunden, alle Besucher zusammen: Mehr wäre kein normaler Andrang und würde den Kalender füllen */
export const MAX_PER_DAY = 20;
/** So lange gilt die geladene Terminliste beim Ansehen; beim Buchen wird immer frisch geladen */
const CACHE_MS = 60_000;
const MINUTE = 60_000;
const HOUR = 60 * MINUTE;

export interface Question {
  frage: string;
  /** Zum Anklicken; leer = freier Text */
  antworten: string[];
}
export interface Answer {
  frage: string;
  antwort: string;
}
/** Was Kunden je Ort in Bestätigung und Erinnerung lesen */
export type Notes = Partial<Record<Place, { anfahrt?: string; vorbereitung?: string }>>;

export class BookingError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export interface Settings {
  enabled: boolean;
  horizonDays: number;
  leadHours: number;
  cancelHours: number;
  stepMinutes: number;
  blockUnassigned: boolean;
  /** Abends auf Anfrage: von, bis und Wochentage (keine = aus) */
  eveningFrom: string;
  eveningTo: string;
  eveningDays: number[];
  mailTo: string | null;
  /** Hier dürfen Kunden Fotos und Pläne mitschicken */
  filePlaces: Place[];
  /** Hier geht am Tag vorher eine Erinnerung raus */
  reminderPlaces: Place[];
  notes: Notes;
  /** Bitte um eine Bewertung am Tag danach; ohne Link aus */
  reviewUrl: string | null;
  reviewPlaces: Place[];
}

export interface Staff {
  userId: string;
  displayName: string;
  publicName: string;
  email: string | null;
  active: boolean;
  hours: Hours;
  /** Wo er Termine übernimmt */
  places: Place[];
  hiwKategorie: number | null;
  hiwKategorieName: string | null;
  hiwKategorieFarbe: string | null;
}

export interface Offer {
  id: string;
  position: number;
  /** Überschrift auf der Website; leer = keine */
  group: string;
  title: string;
  description: string;
  minutes: number;
  bufferMinutes: number;
  /** Der Kunde wählt einen davon */
  places: Place[];
  parts: Part[];
  active: boolean;
  questions: Question[];
  staff: string[];
}

/** Nicht buchbar: an jedem Tag des Zeitraums von `fromMinute` bis `toMinute` (0 bis 1440 = ganzer Tag) */
export interface Absence {
  /** null = genehmigter Urlaub aus der App, wird dort geändert */
  id: string | null;
  userId: string;
  from: string;
  to: string;
  fromMinute: number;
  toMinute: number;
  note: string | null;
}

export interface Booking {
  id: string;
  offerTitle: string;
  place: Place;
  userId: string;
  staffName: string;
  staffEmail: string | null;
  startsAt: Date;
  endsAt: Date;
  name: string;
  email: string;
  phone: string;
  address: string | null;
  message: string | null;
  answers: Answer[];
  filesFolder: string | null;
  reviewOk: boolean;
  eventId: string;
  cancelledAt: Date | null;
}

/** Anfrage für den Abend, noch kein Termin */
export interface Wish extends Customer {
  id: string;
  offerId: string | null;
  offerTitle: string;
  startsAt: Date;
  endsAt: Date;
}

export interface Customer {
  /** Wo der Termin stattfinden soll */
  place: Place;
  name: string;
  email: string;
  phone: string;
  address: string | null;
  message: string | null;
  answers: Answer[];
  /** Ordner mit den mitgeschickten Dateien */
  filesFolder: string | null;
  /** Darf nach dem Termin um eine Bewertung gebeten werden */
  reviewOk: boolean;
}

export interface Slot {
  start: Date;
  end: Date;
  part: Part;
  /** Mitarbeiter, die dann frei sind; wer an dem Tag am wenigsten vorhat, zuerst */
  staff: Staff[];
}

export const getSettings = async (db: Db): Promise<Settings> => (await db.query(
  `SELECT enabled, horizon_days AS "horizonDays", lead_hours AS "leadHours", cancel_hours AS "cancelHours",
     step_minutes AS "stepMinutes", block_unassigned AS "blockUnassigned",
     evening_from AS "eveningFrom", evening_to AS "eveningTo", evening_days AS "eveningDays", mail_to AS "mailTo",
     file_places AS "filePlaces", reminder_places AS "reminderPlaces", notes, review_url AS "reviewUrl", review_places AS "reviewPlaces" FROM booking_settings`)).rows[0];

export const getStaff = async (db: Db): Promise<Staff[]> => (await db.query(
  `SELECT s.user_id AS "userId", u.display_name AS "displayName", s.public_name AS "publicName", u.email, u.active, s.hours, s.places,
     u.hiw_kategorie AS "hiwKategorie", u.hiw_kategorie_name AS "hiwKategorieName", u.hiw_kategorie_farbe AS "hiwKategorieFarbe"
   FROM booking_staff s JOIN users u ON u.id = s.user_id ORDER BY u.display_name`)).rows;

/** Halbe Urlaubstage teilen den Tag um 13 Uhr; bei einzelnen freien Stunden steht keine Uhrzeit fest, dann gilt der ganze Tag */
export const getAbsences = async (db: Db): Promise<Absence[]> => (await db.query(
  `SELECT id, user_id AS "userId", to_char(from_date, 'YYYY-MM-DD') AS "from", to_char(to_date, 'YYYY-MM-DD') AS "to",
     from_minute AS "fromMinute", to_minute AS "toMinute", note
   FROM booking_absences WHERE to_date >= current_date - 1
   UNION ALL
   SELECT NULL, r.user_id, to_char(d, 'YYYY-MM-DD'), to_char(d, 'YYYY-MM-DD'),
     CASE WHEN r.portion = 'nachmittag' OR (r.first_half AND d = r.from_date) THEN 780 ELSE 0 END,
     CASE WHEN r.portion = 'vormittag' OR (r.last_half AND d = r.to_date) THEN 780 ELSE 1440 END, NULL
   FROM leave_requests r CROSS JOIN generate_series(greatest(r.from_date, current_date - 1), r.to_date, interval '1 day') d
   WHERE r.status = 'genehmigt'
   ORDER BY 3, 5`)).rows;

export const getOffers = async (db: Db): Promise<Offer[]> => (await db.query(
  `SELECT o.id, o.position, o.title, o.description, o.minutes, o.buffer_minutes AS "bufferMinutes", o.places, o.parts, o.active, o.questions, o.group_title AS "group",
     coalesce(array_agg(s.user_id::text) FILTER (WHERE s.user_id IS NOT NULL), '{}') AS staff
   FROM booking_offers o LEFT JOIN booking_offer_staff s ON s.offer_id = o.id GROUP BY o.id ORDER BY o.position, o.title`)).rows;

const bookingColumns = `b.id, b.offer_title AS "offerTitle", b.place, b.user_id AS "userId", b.staff_name AS "staffName", u.email AS "staffEmail",
  b.starts_at AS "startsAt", b.ends_at AS "endsAt", b.name, b.email, b.phone, b.address, b.message, b.answers,
  b.files_folder AS "filesFolder", b.review_ok AS "reviewOk",
  b.calendar_event_id AS "eventId", b.cancelled_at AS "cancelledAt"`;
export const fromBookings = `SELECT ${bookingColumns} FROM bookings b JOIN users u ON u.id = b.user_id`;

export const upcomingBookings = async (db: Db): Promise<Booking[]> =>
  (await db.query(`${fromBookings} WHERE b.ends_at > now() AND b.cancelled_at IS NULL ORDER BY b.starts_at`)).rows;
export const bookingById = async (db: Db, id: string): Promise<Booking | undefined> =>
  (await db.query(`${fromBookings} WHERE b.id = $1`, [id])).rows[0];
export const bookingByToken = async (db: Db, token: string): Promise<Booking | undefined> =>
  (await db.query(`${fromBookings} WHERE $1 IN (b.token_hash, b.reminder_token_hash)`, [sha256(token)])).rows[0];

const fromRequests = `SELECT id, offer_id AS "offerId", offer_title AS "offerTitle", place, starts_at AS "startsAt", ends_at AS "endsAt",
  name, email, phone, address, message, answers, files_folder AS "filesFolder", review_ok AS "reviewOk" FROM booking_requests WHERE status = 'offen'`;
export const openWishes = async (db: Db): Promise<Wish[]> =>
  (await db.query(`${fromRequests} AND starts_at > now() ORDER BY starts_at, created_at`)).rows;
const wishById = async (db: Db, id: string): Promise<Wish | undefined> => (await db.query(`${fromRequests} AND id = $1`, [id])).rows[0];

/** Ohne HIW-Farbe lassen sich die Termine eines Mitarbeiters nicht erkennen: Dann darf ihn niemand buchen. */
export const bookable = (s: Staff) => s.active && s.hiwKategorie !== null && !!s.hiwKategorieName;

// ---------- Rechnen mit Zeiten ----------

const localStamp = new Intl.DateTimeFormat("sv-SE", { timeZone: TIME_ZONE, dateStyle: "short", timeStyle: "medium" });
/** Abstand der deutschen Zeit zu UTC in Millisekunden */
const offset = (ms: number) => Date.parse(`${localStamp.format(ms).replace(" ", "T")}Z`) - Math.floor(ms / 1000) * 1000;

/** Uhrzeit in Deutschland („2027-01-05“, 540 = 9 Uhr) als Zeitpunkt, auch bei Sommerzeit */
export function berlinTime(day: string, minutes: number): Date {
  const wall = Date.parse(`${day}T00:00:00Z`) + minutes * MINUTE;
  return new Date(wall - offset(wall - offset(wall)));
}

export const toMinutes = (t: string) => Number(t.slice(0, 2)) * 60 + Number(t.slice(3, 5));
const weekday = (day: string) => String(new Date(`${day}T00:00:00Z`).getUTCDay() || 7);

/** Zeitraum eines Termins; ganztägige gelten den ganzen Tag in deutscher Zeit */
function span(e: CalendarEvent): [number, number] {
  if (!e.allDay) return [Date.parse(e.start), Date.parse(e.end)];
  return [berlinTime(e.start.slice(0, 10), 0).getTime(), berlinTime(e.end.slice(0, 10), 0).getTime()];
}

/** Termin ohne erkennbaren Mitarbeiter: keine HIW-Farbe, kein „[Name]“ und nicht aus der App */
export const isUnassigned = (e: CalendarEvent) => e.hiwKategorie === null && !HIW_PREFIX.test(e.title) && !e.createdById;

/** Alles, was zum Rechnen nötig ist; ohne Datenbank, damit es sich gut testen lässt */
export interface SlotInput {
  offer: Offer;
  staff: Staff[];
  settings: Settings;
  events: CalendarEvent[];
  /** Betriebsferien */
  closed: { from: string; to: string }[];
  absences: Absence[];
  /** Abstand, den schon gebuchte Online-Termine brauchen (Termin-ID → Minuten) */
  buffers: Map<string, number>;
  now: Date;
  /** Nur Mitarbeiter, die Termine an diesem Ort übernehmen; fehlt er, genügt einer der Orte des Angebots */
  place?: Place;
}

export function freeSlots(i: SlotInput): Slot[] {
  const { offer, settings } = i;
  const today = berlinDay(i.now);
  const earliest = i.now.getTime() + settings.leadHours * HOUR;
  const places = i.place ? [i.place] : offer.places;
  const people = i.staff.filter((s) => bookable(s) && offer.staff.includes(s.userId) && places.some((p) => s.places.includes(p))).map((s) => ({
    staff: s,
    busy: i.events.filter((e) => isOwnEvent(e, { id: s.userId, hiwKategorie: s.hiwKategorie, hiwKategorieName: s.hiwKategorieName })
      || (settings.blockUnassigned && !e.allDay && isUnassigned(e))).map((e) => {
      const [from, to] = span(e);
      const buffer = (i.buffers.get(e.id) ?? 0) * MINUTE;
      return [from - buffer, to + buffer] as const;
    }),
  }));
  const slots: Slot[] = [];
  for (const day of eachDay(today, addDays(today, settings.horizonDays))) {
    if (holidayName(day) || i.closed.some((c) => c.from <= day && day <= c.to)) continue;
    const found = new Map<number, Slot & { load: Map<string, number> }>();
    const dayStart = berlinTime(day, 0).getTime(), dayEnd = berlinTime(addDays(day, 1), 0).getTime();
    for (const { staff, busy: events } of people) {
      const away = i.absences.filter((a) => a.userId === staff.userId && a.from <= day && day <= a.to)
        .map((a) => [berlinTime(day, a.fromMinute).getTime(), berlinTime(day, a.toMinute).getTime()] as const);
      const busy = [...events, ...away];
      const load = busy.filter(([from, to]) => from < dayEnd && to > dayStart).length;
      for (const part of PARTS) {
        const window = staff.hours[weekday(day)]?.[part];
        if (!window || !offer.parts.includes(part)) continue;
        const end = toMinutes(window[1]);
        for (let m = toMinutes(window[0]); m + offer.minutes <= end; m += settings.stepMinutes) {
          const from = berlinTime(day, m).getTime();
          const to = from + offer.minutes * MINUTE;
          const buffer = offer.bufferMinutes * MINUTE;
          if (from < earliest || busy.some(([a, b]) => a < to + buffer && b > from - buffer)) continue;
          const slot = found.get(from) ?? { start: new Date(from), end: new Date(to), part, staff: [] as Staff[], load: new Map<string, number>() };
          if (!slot.load.has(staff.userId)) slot.staff.push(staff);
          slot.load.set(staff.userId, load);
          found.set(from, slot);
        }
      }
    }
    for (const { load, ...slot } of [...found.values()].sort((a, b) => a.start.getTime() - b.start.getTime())) {
      slot.staff.sort((a, b) => load.get(a.userId)! - load.get(b.userId)!);
      slots.push(slot);
    }
  }
  return slots;
}

/** Dieselbe Rechnung, nur mit den Abendzeiten für Anfragen statt der eigenen Zeitfenster */
export function asEvening(i: SlotInput): SlotInput {
  const { eveningFrom, eveningTo, eveningDays } = i.settings;
  const hours: Hours = Object.fromEntries(eveningDays.map((d) => [d, { abend: [eveningFrom, eveningTo] }]));
  return { ...i, offer: { ...i.offer, parts: ["abend"] }, staff: i.staff.map((s) => ({ ...s, hours })) };
}

// ---------- Texte ----------

export const placeText: Record<Place, string> = { showroom: "Im Showroom", vorort: "Bei Ihnen vor Ort", telefon: "Telefonisch", video: "Per Videokonferenz" };

export const whereText = (b: Pick<Booking, "place" | "address" | "phone">) =>
  b.place === "showroom" ? `${COMPANY.name}, ${COMPANY.street}, ${COMPANY.city}`
    : b.place === "vorort" ? b.address ?? ""
    : b.place === "video" ? "Den Link schicken wir Ihnen vor dem Termin per E-Mail."
    : `Wir rufen Sie an: ${b.phone}`;

/** Was der Kunde in E-Mails und auf der Absageseite über seinen Termin liest */
export const customerFacts = (b: Booking): [string, string][] => [
  ["Termin", b.offerTitle],
  ["Wann", whenText(b)],
  ["Wo", `${placeText[b.place]}\n${whereText(b)}`],
  ["Ihr Fachplaner", b.staffName],
];

/** Hinweise zum Ort für Bestätigung und Erinnerung */
export const noteFacts = (s: Pick<Settings, "notes">, place: Place): [string, string][] => {
  const n = s.notes[place];
  return [...(n?.anfahrt ? [["Anfahrt und Parken", n.anfahrt] as [string, string]] : []), ...(n?.vorbereitung ? [["Zur Vorbereitung", n.vorbereitung] as [string, string]] : [])];
};

/** Nur Fragen des Angebots und nur Antworten, die zur Auswahl standen; alles ist freiwillig */
export const knownAnswers = (offer: Pick<Offer, "questions">, given: Answer[]): Answer[] => offer.questions.flatMap((q) => {
  const antwort = given.find((a) => a.frage === q.frage)?.antwort;
  return antwort && (!q.antworten.length || q.antworten.includes(antwort)) ? [{ frage: q.frage, antwort }] : [];
});

/** „Dienstag, 5. Januar 2027, 10:00 bis 11:00 Uhr“ */
export function whenText(b: Pick<Booking, "startsAt" | "endsAt">) {
  const day = new Intl.DateTimeFormat("de-DE", { timeZone: TIME_ZONE, weekday: "long", day: "numeric", month: "long", year: "numeric" });
  const time = new Intl.DateTimeFormat("de-DE", { timeZone: TIME_ZONE, hour: "2-digit", minute: "2-digit" });
  return `${day.format(b.startsAt)}, ${time.format(b.startsAt)} bis ${time.format(b.endsAt)} Uhr`;
}

/**
 * Der Abgleich mit HIW liest „HIW-Kunde 12345:“ und Zeilen mit „---“ aus der Notiz. Was ein Besucher der Website
 * eintippt, darf dort nichts auslösen (z. B. einen fremden Kunden verknüpfen). Ersetzen statt löschen: Aus dem Rest
 * darf kein neues Kennzeichen entstehen.
 */
const harmless = (s: string) => s.replace(/HIW/gi, "H I W").replace(/-{3,}/g, "–").replace(/</g, "‹").replace(/>/g, "›");
/** Mehrzeiliger Text: Keine Zeile darf so beginnen, als käme sie vom Büro (z. B. „Auftrag 123“) */
const quoted = (s: string) => harmless(s).split(/\r\n|[\n\r\v\f\u0085\u2028\u2029]/).join("\n| ");

/** Notiz im Kalender. Die Zeile „Kunde: …“ hat die Form, die der Lieferschein der App versteht; sie darf nicht am Anfang stehen. */
export const eventNote = (offer: Pick<Offer, "title">, c: Customer) => [
  "Online gebucht über die Website",
  `${offer.title} (${placeText[c.place]})`,
  harmless(`Kunde: ${[c.name, c.address, `Tel. ${c.phone}`].filter(Boolean).join(", ")}`),
  `E-Mail: ${c.email}`,
  ...c.answers.map((a) => harmless(`${a.frage} ${a.antwort.replace(/\s+/g, " ")}`)),
  ...(c.message ? [quoted(`Nachricht: ${c.message}`)] : []),
  ...(c.filesFolder ? [harmless(`Fotos und Pläne: Daten/${c.filesFolder}`)] : []),
].join("\n");

// ---------- Buchen und absagen ----------

export interface Booked {
  booking: Booking;
  /** Für den Link zum Absagen; gespeichert ist nur die Prüfsumme */
  token: string;
  event: CalendarEvent;
}

export class Bookings {
  private cache: { until: number; key: string; events: Promise<CalendarEvent[]> } | null = null;

  constructor(private db: Db, private calendar: CalendarProvider | null) {}

  private queue: Promise<unknown> = Promise.resolve();

  /** Nacheinander, sonst könnten zwei Besucher gleichzeitig dieselbe Zeit bekommen (es läuft nur ein App-Server) */
  private oneByOne<T>(work: () => Promise<T>): Promise<T> {
    const result = this.queue.then(work);
    this.queue = result.catch(() => {});
    return result;
  }

  private cal() {
    if (!this.calendar) throw new BookingError(503, "Die Online-Buchung ist gerade nicht möglich. Bitte rufen Sie uns an.");
    return this.calendar;
  }

  /** Mit Rand davor und danach, damit auch Termine zählen, die nur mit ihrem Abstand hineinragen */
  private events(from: Date, to: Date, fresh: boolean) {
    const load = () => this.cal().list(new Date(from.getTime() - 24 * HOUR), new Date(to.getTime() + 24 * HOUR));
    if (fresh) return load();
    const key = berlinDay(from) + berlinDay(to);
    if (this.cache?.key === key && this.cache.until > Date.now()) return this.cache.events;
    const entry = { key, until: Date.now() + CACHE_MS, events: load() };
    this.cache = entry;
    entry.events.catch(() => { if (this.cache === entry) this.cache = null; });
    return entry.events;
  }

  /** `evening`: statt der Zeitfenster die Abendzeiten, die Kunden nur anfragen können */
  async slots(offerId: string, o: { fresh?: boolean; preview?: boolean; now?: Date; evening?: boolean; place?: Place } = {}): Promise<{ offer: Offer; slots: Slot[] }> {
    const now = o.now ?? new Date();
    const [settings, staff, offers] = await Promise.all([getSettings(this.db), getStaff(this.db), getOffers(this.db)]);
    const offer = offers.find((x) => x.id === offerId && (x.active || o.preview));
    if (!settings.enabled && !o.preview) throw new BookingError(503, "Die Online-Buchung ist zurzeit ausgeschaltet. Bitte rufen Sie uns an.");
    if (!offer) throw new BookingError(404, "Dieses Angebot gibt es nicht mehr.");
    const last = addDays(berlinDay(now), settings.horizonDays);
    const [events, closed, buffers, absences] = await Promise.all([
      this.events(now, berlinTime(addDays(last, 1), 0), !!o.fresh),
      this.db.query(`SELECT to_char(from_date, 'YYYY-MM-DD') AS "from", to_char(to_date, 'YYYY-MM-DD') AS "to" FROM leave_blocks WHERE kind = 'ferien'`),
      this.db.query("SELECT calendar_event_id AS id, buffer_minutes AS minutes FROM bookings WHERE cancelled_at IS NULL AND ends_at > now() - interval '1 day'"),
      getAbsences(this.db),
    ]);
    const input: SlotInput = { offer, staff, settings, events, absences, closed: closed.rows, now, place: o.place, buffers: new Map(buffers.rows.map((r) => [r.id, r.minutes])) };
    const slots = freeSlots(input);
    if (!o.evening) return { offer, slots };
    const direct = new Set(slots.map((s) => s.start.getTime()));
    return { offer, slots: freeSlots(asEvening(input)).filter((s) => !direct.has(s.start.getTime())) };
  }

  /** Bucht verbindlich. Der Kalender wird dabei frisch geladen; immer nur eine Buchung auf einmal. */
  async book(offerId: string, start: Date, c: Customer): Promise<Booked> {
    return this.oneByOne(async () => {
      const { offer, slots } = await this.slots(offerId, { fresh: true, place: c.place });
      const slot = slots.find((s) => s.start.getTime() === start.getTime());
      if (!slot) throw new BookingError(409, "Diese Zeit ist leider gerade vergeben worden. Bitte wählen Sie eine andere.");
      await this.checkCustomer(offer, c);
      return this.create(offer, slot, slot.staff[0]!, { ...c, answers: knownAnswers(offer, c.answers) });
    });
  }

  private async checkCustomer(offer: Offer, c: Customer) {
    if (!offer.places.includes(c.place)) throw new BookingError(400, "Dieses Angebot gibt es an diesem Ort nicht. Bitte wählen Sie einen anderen.");
    if (c.place === "vorort" && !c.address) throw new BookingError(400, "Bitte geben Sie die Adresse an, zu der wir kommen sollen.");
    const open = await this.db.query(`SELECT (SELECT count(*) FROM bookings WHERE lower(email) = lower($1) AND cancelled_at IS NULL AND ends_at > now())::int
      + (SELECT count(*) FROM booking_requests WHERE lower(email) = lower($1) AND status = 'offen' AND ends_at > now())::int AS n`, [c.email]);
    if (open.rows[0].n >= MAX_OPEN) throw new BookingError(409, `Mit dieser E-Mail-Adresse sind schon ${MAX_OPEN} Termine gebucht oder angefragt. Bitte rufen Sie uns an.`);
    // Zugesagte Anfragen stehen schon als Buchung da
    const today = await this.db.query(`SELECT (SELECT count(*) FROM bookings WHERE created_at > now() - interval '24 hours')::int
      + (SELECT count(*) FROM booking_requests WHERE created_at > now() - interval '24 hours' AND status <> 'zugesagt')::int AS n`);
    if (today.rows[0].n >= MAX_PER_DAY) throw new BookingError(429, "Online sind heute keine weiteren Buchungen möglich. Bitte rufen Sie uns an.");
  }

  /** Legt den Termin im Kalender an und speichert die Buchung */
  private async create(offer: Offer, slot: Pick<Slot, "start" | "end">, staff: Staff, c: Customer): Promise<Booked> {
    const calendar = this.cal();
    const event = await calendar.create({
      // HIW zeigt höchstens 40 Zeichen, deshalb steht der Kunde vorn
      title: stripPrefix(`${harmless(c.name)}: ${offer.title}`) || offer.title,
      start: slot.start.toISOString(),
      end: slot.end.toISOString(),
      location: c.place === "telefon" ? null : c.place === "video" ? "Videokonferenz" : harmless(whereText(c)),
      description: eventNote(offer, c),
      hiwKategorie: { nr: staff.hiwKategorie!, name: staff.hiwKategorieName!, color: staff.hiwKategorieFarbe },
    }, { id: staff.userId, name: staff.displayName });
    this.cache = null;
    try {
      const token = newToken();
      const r = await this.db.query(
        `INSERT INTO bookings (token_hash, offer_id, offer_title, place, buffer_minutes, user_id, staff_name, starts_at, ends_at,
           name, email, phone, address, message, calendar_event_id, answers, files_folder, review_ok)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17, $18) RETURNING id`,
        [sha256(token), offer.id, offer.title, c.place, offer.bufferMinutes, staff.userId, staff.publicName, slot.start, slot.end,
          c.name, c.email, c.phone, c.address, c.message, event.id, JSON.stringify(c.answers), c.filesFolder, c.reviewOk]);
      return { booking: (await bookingById(this.db, r.rows[0].id))!, token, event };
    } catch (e) {
      // Ohne Buchung darf auch kein Termin im Kalender stehen bleiben
      await calendar.remove(event.id).catch(() => {});
      throw e;
    }
  }

  // ---------- Abends auf Anfrage ----------

  async request(offerId: string, start: Date, c: Customer): Promise<{ wish: Wish; staff: Staff[] }> {
    return this.oneByOne(async () => {
      const { offer, slots } = await this.slots(offerId, { evening: true, place: c.place });
      const slot = slots.find((s) => s.start.getTime() === start.getTime());
      if (!slot) throw new BookingError(409, "Diese Zeit ist leider gerade vergeben worden. Bitte wählen Sie eine andere.");
      await this.checkCustomer(offer, c);
      const answers = knownAnswers(offer, c.answers);
      const r = await this.db.query(
        `INSERT INTO booking_requests (offer_id, offer_title, place, starts_at, ends_at, name, email, phone, address, message, answers, files_folder, review_ok)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13) RETURNING id`,
        [offer.id, offer.title, c.place, slot.start, slot.end, c.name, c.email, c.phone, c.address, c.message, JSON.stringify(answers), c.filesFolder, c.reviewOk]);
      return { wish: (await wishById(this.db, r.rows[0].id))!, staff: slot.staff };
    });
  }

  /** Wer das Angebot macht und die Zeit laut Kalender noch frei hat */
  async freeFor(w: Wish, fresh = false): Promise<{ offer: Offer; staff: Staff[] } | null> {
    const [settings, staff, offers, absences] = await Promise.all([getSettings(this.db), getStaff(this.db), getOffers(this.db), getAbsences(this.db)]);
    const offer = offers.find((x) => x.id === w.offerId);
    if (!offer) return null;
    const day = berlinDay(w.startsAt);
    const at = (d: Date) => new Intl.DateTimeFormat("de-DE", { timeZone: TIME_ZONE, hour: "2-digit", minute: "2-digit" }).format(d);
    const minutes = (w.endsAt.getTime() - w.startsAt.getTime()) / MINUTE;
    // Nur genau diese Zeit; Vorlauf, Betriebsferien und geänderte Abendzeiten entscheidet, wer zusagt
    const slots = freeSlots(asEvening({
      offer: { ...offer, minutes }, place: w.place, staff, absences, closed: [], buffers: new Map(), now: new Date(),
      settings: { ...settings, leadHours: 0, horizonDays: 60, eveningFrom: at(w.startsAt), eveningTo: at(w.endsAt), eveningDays: [1, 2, 3, 4, 5, 6, 7] },
      events: await this.events(berlinTime(day, 0), berlinTime(addDays(day, 1), 0), fresh),
    }));
    return { offer, staff: slots.find((s) => s.start.getTime() === w.startsAt.getTime())?.staff ?? [] };
  }

  /** Sagt eine Anfrage zu: Daraus wird ein normaler Termin; undefined = schon beantwortet */
  async accept(id: string, userId: string): Promise<Booked | undefined> {
    return this.oneByOne(async () => {
      const wish = await wishById(this.db, id);
      if (!wish) return undefined;
      const free = await this.freeFor(wish, true);
      const staff = free?.staff.find((s) => s.userId === userId);
      if (!free || !staff) throw new BookingError(409, "Dieser Mitarbeiter hat zu der Zeit inzwischen etwas anderes. Bitte einen anderen wählen oder ablehnen.");
      const booked = await this.create(free.offer, { start: wish.startsAt, end: wish.endsAt }, staff, wish);
      await this.db.query("UPDATE booking_requests SET status = 'zugesagt' WHERE id = $1", [id]);
      return booked;
    });
  }

  async decline(id: string): Promise<Wish | undefined> {
    return this.oneByOne(async () => {
      const wish = await wishById(this.db, id);
      if (wish) await this.db.query("UPDATE booking_requests SET status = 'abgelehnt' WHERE id = $1", [id]);
      return wish;
    });
  }

  /**
   * Beginn und Ende, wie sie jetzt im Firmenkalender stehen: Das Büro kann den Termin dort verschoben haben.
   * Ohne Kalender gilt die gebuchte Zeit.
   */
  async current(b: Booking): Promise<Booking> {
    const e = b.cancelledAt ? null : await this.calendar?.get(b.eventId).catch(() => null);
    return e && !e.allDay ? { ...b, startsAt: new Date(e.start), endsAt: new Date(e.end) } : b;
  }

  /** Wie `current`, aber undefined, wenn das Büro den Termin im Kalender gelöscht hat, und mit Fehler, wenn der Kalender nicht antwortet */
  async stillOn(b: Booking): Promise<Booking | undefined> {
    const e = await this.cal().get(b.eventId);
    if (!e) return undefined;
    return e.allDay ? b : { ...b, startsAt: new Date(e.start), endsAt: new Date(e.end) };
  }

  /** Die Dateien des Kunden ließen sich nicht ablegen */
  async forgetFiles(folder: string) {
    await this.db.query("UPDATE bookings SET files_folder = NULL WHERE files_folder = $1", [folder]);
    await this.db.query("UPDATE booking_requests SET files_folder = NULL WHERE files_folder = $1", [folder]);
  }

  /** Sagt ab und gibt die Zeit im Kalender wieder frei; undefined = war schon abgesagt */
  async cancel(id: string, by: "kunde" | "firma"): Promise<{ booking: Booking; event: CalendarEvent | null } | undefined> {
    const calendar = this.cal();
    return this.oneByOne(async () => {
      const q = this.db;
      const saved = await bookingById(q, id);
      if (!saved || saved.cancelledAt) return undefined;
      const event = await calendar.get(saved.eventId);
      const booking = event && !event.allDay ? { ...saved, startsAt: new Date(event.start), endsAt: new Date(event.end) } : saved;
      if (by === "kunde") {
        const { cancelHours } = await getSettings(q);
        if (!cancellable(booking, cancelHours)) throw new BookingError(409, "Online lässt sich dieser Termin nicht mehr absagen. Bitte rufen Sie uns an.");
      }
      if (event) await calendar.remove(event.id);
      this.cache = null;
      await q.query("UPDATE bookings SET cancelled_at = now(), cancelled_by = $2 WHERE id = $1", [id, by]);
      return { booking, event };
    });
  }

  /** Angaben von Kunden löschen, deren Termin lange vorbei ist */
  async cleanup() {
    await this.db.query("DELETE FROM booking_requests WHERE ends_at < now() - make_interval(days => $1)", [KEEP_DAYS]);
    return (await this.db.query("DELETE FROM bookings WHERE ends_at < now() - make_interval(days => $1)", [KEEP_DAYS])).rowCount ?? 0;
  }
}

export const cancellable = (b: Pick<Booking, "startsAt">, cancelHours: number) => b.startsAt.getTime() - Date.now() >= cancelHours * HOUR;
