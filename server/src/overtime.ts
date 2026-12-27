import type { PoolClient } from "pg";
import type { AppUser } from "./auth.js";
import { tx, type Db } from "./db.js";
import { takenId } from "./repeats.js";

export type OvertimeKind = "ueberstunden" | "freizeit" | "anfangsstand";

export interface OvertimeRow {
  id: string;
  userId: string;
  userName: string;
  kind: OvertimeKind;
  /** yyyy-MM-dd */
  date: string;
  minutes: number;
  customerName: string | null;
  hiwKundnr: number | null;
  note: string | null;
  status: "offen" | "freigegeben" | "abgelehnt";
  createdById: string;
  createdByName: string;
  decidedByName: string | null;
  decidedAt: Date | null;
  rejectReason: string | null;
  /** Freizeit aus einem Antrag unter „Urlaub“; ändern lässt sie sich nur dort */
  leaveRequestId: string | null;
  version: number;
}

export interface OvertimeAccount {
  userId: string;
  userName: string;
  active: boolean;
  startMinutes: number;
  overtimeMinutes: number;
  timeOffMinutes: number;
  /** Aktueller Stand */
  balance: number;
  openOvertime: number;
  openTimeOff: number;
}

export class OvertimeError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export const canView = (u: AppUser) => u.role === "admin" || u.canViewOvertime;
export const canApprove = (u: AppUser) => u.role === "admin" || u.canApproveOvertime;
export const canBook = (u: AppUser) => u.role === "admin" || u.canBookTimeOff;

/** Kalendertag in Deutschland als „yyyy-MM-dd“ */
export const berlinDay = (d: Date) => new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Berlin" }).format(d);

/** 150 → „2 Std. 30 Min.“ */
export function durationText(minutes: number) {
  const abs = Math.abs(minutes);
  const parts = [Math.floor(abs / 60) ? `${Math.floor(abs / 60)} Std.` : "", abs % 60 || abs < 60 ? `${abs % 60} Min.` : ""];
  return (minutes < 0 ? "−" : "") + parts.filter(Boolean).join(" ");
}

/** „2026-12-18“ → „18.12.2026“ */
export const dateText = (day: string) => day.split("-").reverse().join(".");

const select = `SELECT o.id, o.user_id AS "userId", u.display_name AS "userName", o.kind,
  to_char(o.work_date, 'YYYY-MM-DD') AS date, o.minutes, o.customer_name AS "customerName",
  o.hiw_kundnr AS "hiwKundnr", o.note, o.status, o.created_by AS "createdById", c.display_name AS "createdByName",
  d.display_name AS "decidedByName", o.decided_at AS "decidedAt", o.reject_reason AS "rejectReason",
  o.leave_request_id AS "leaveRequestId", o.version
  FROM overtime o JOIN users u ON u.id = o.user_id JOIN users c ON c.id = o.created_by
  LEFT JOIN users d ON d.id = o.decided_by`;

export async function findEntry(db: Db | PoolClient, id: string): Promise<OvertimeRow> {
  const row = (await db.query<OvertimeRow>(`${select} WHERE o.id = $1`, [id])).rows[0];
  if (!row) throw new OvertimeError(404, "Eintrag nicht gefunden");
  return row;
}

export async function entriesOf(db: Db, userId: string) {
  return (await db.query<OvertimeRow>(
    `${select} WHERE o.user_id = $1 ORDER BY o.work_date DESC, o.created_at DESC LIMIT 1000`, [userId])).rows;
}

/** Alle offenen Anträge, die dieser Benutzer entscheiden darf (eigene nur als Admin) */
export async function openFor(db: Db, user: AppUser) {
  return (await db.query<OvertimeRow>(
    `${select} WHERE o.status = 'offen' AND ($1 OR o.user_id <> $2) ORDER BY o.work_date, o.created_at`,
    [user.role === "admin", user.id])).rows;
}

/** Zuletzt entschiedene Anträge der Mitarbeiter (ohne Buchungen des Büros) */
export async function recentlyDecided(db: Db) {
  return (await db.query<OvertimeRow>(
    `${select} WHERE o.status <> 'offen' AND o.user_id = o.created_by AND o.kind <> 'anfangsstand' AND o.leave_request_id IS NULL
     ORDER BY o.decided_at DESC LIMIT 100`)).rows;
}

export async function entriesInRange(db: Db, from?: string, to?: string) {
  return (await db.query<OvertimeRow>(
    `${select} WHERE o.kind <> 'anfangsstand' AND ($1::date IS NULL OR o.work_date >= $1)
       AND ($2::date IS NULL OR o.work_date <= $2)
     ORDER BY o.work_date, u.display_name, o.created_at`, [from ?? null, to ?? null])).rows;
}

const accountSelect = `SELECT u.id AS "userId", u.display_name AS "userName", u.active,
  s.start AS "startMinutes", s.plus AS "overtimeMinutes", s.minus AS "timeOffMinutes",
  s.start + s.plus - s.minus AS balance, s.open_plus AS "openOvertime", s.open_minus AS "openTimeOff"
  FROM users u CROSS JOIN LATERAL (SELECT
    COALESCE(sum(minutes) FILTER (WHERE kind = 'anfangsstand'), 0)::int AS start,
    COALESCE(sum(minutes) FILTER (WHERE kind = 'ueberstunden' AND status = 'freigegeben'), 0)::int AS plus,
    COALESCE(sum(minutes) FILTER (WHERE kind = 'freizeit' AND status = 'freigegeben'), 0)::int AS minus,
    COALESCE(sum(minutes) FILTER (WHERE kind = 'ueberstunden' AND status = 'offen'), 0)::int AS open_plus,
    COALESCE(sum(minutes) FILTER (WHERE kind = 'freizeit' AND status = 'offen'), 0)::int AS open_minus
    FROM overtime WHERE user_id = u.id) s`;

export async function accountOf(db: Db | PoolClient, userId: string): Promise<OvertimeAccount> {
  const row = (await db.query<OvertimeAccount>(`${accountSelect} WHERE u.id = $1`, [userId])).rows[0];
  if (!row) throw new OvertimeError(404, "Mitarbeiter nicht gefunden");
  return row;
}

/** Konten aller Mitarbeiter, höchster Stand zuerst. Gesperrte nur, solange noch etwas auf dem Konto ist. */
export async function accounts(db: Db) {
  const rows = (await db.query<OvertimeAccount>(`${accountSelect} ORDER BY balance DESC, u.display_name`)).rows;
  return rows.filter((a) => a.active || a.balance !== 0 || a.openOvertime || a.openTimeOff);
}

export interface EntryInput {
  kind: "ueberstunden" | "freizeit";
  date: string;
  minutes: number;
  customerName: string | null;
  hiwKundnr?: number | null;
  note: string | null;
}

/** Sperrt das Konto eines Mitarbeiters bis zum Ende der Transaktion, damit der Stand nicht doppelt verplant wird. */
const lockAccount = (c: PoolClient, userId: string) => c.query("SELECT 1 FROM users WHERE id = $1 FOR UPDATE", [userId]);

async function requireBalance(c: PoolClient, userId: string, minutes: number) {
  const { balance } = await accountOf(c, userId);
  if (minutes > balance) {
    throw new OvertimeError(409, `So viel ist nicht auf dem Stundenkonto. Aktueller Stand: ${durationText(balance)}`);
  }
}

function checkDate(b: EntryInput) {
  if (b.kind === "ueberstunden" && b.date > berlinDay(new Date())) throw new OvertimeError(400, "Das Datum liegt in der Zukunft");
}

/** Ergebnis des Anlegens; `repeated`: war schon gespeichert, nichts Neues entstanden */
export interface Created {
  entry: OvertimeRow;
  repeated: boolean;
}

/** Schon gespeicherter Eintrag mit dieser Kennung. Erst nach der Sperre des Kontos fragen. */
async function savedBefore(c: PoolClient, id: string | undefined, user: AppUser): Promise<Created | null> {
  const entry = id && (await c.query<OvertimeRow>(`${select} WHERE o.id = $1`, [id])).rows[0];
  if (!entry) return null;
  if (entry.createdById !== user.id) throw takenId();
  return { entry, repeated: true };
}

/** `id`: Kennung aus der App, siehe `repeats.ts` */
export function createEntry(db: Db, user: AppUser, b: EntryInput, id?: string): Promise<Created> {
  checkDate(b);
  return tx(db, async (c) => {
    await lockAccount(c, user.id);
    const old = await savedBefore(c, id, user);
    if (old) return old;
    if (b.kind === "freizeit") await requireBalance(c, user.id, b.minutes);
    const customer = b.kind === "ueberstunden" ? b.customerName : null;
    const r = await c.query(
      `INSERT INTO overtime (id, user_id, created_by, kind, work_date, minutes, customer_name, hiw_kundnr, note)
       VALUES (COALESCE($8, gen_random_uuid()), $1, $1, $2, $3, $4, $5, $6, $7) RETURNING id`,
      [user.id, b.kind, b.date, b.minutes, customer, customer ? b.hiwKundnr ?? null : null, b.note, id ?? null]);
    return { entry: await findEntry(c, r.rows[0].id), repeated: false };
  });
}

const requireOvertimeOnly = (e: OvertimeRow) => {
  if (e.leaveRequestId) throw new OvertimeError(409, "Diese Freizeit gehört zu einem Antrag unter „Urlaub“ und lässt sich nur dort ändern.");
};

/** Eigener, noch nicht freigegebener Eintrag; sonst eine verständliche Fehlermeldung */
async function requireEditable(c: PoolClient, id: string, userId: string) {
  const e = await findEntry(c, id);
  if (e.userId !== userId) throw new OvertimeError(404, "Eintrag nicht gefunden");
  requireOvertimeOnly(e);
  if (e.createdById !== userId || e.kind === "anfangsstand") throw new OvertimeError(409, "Diese Buchung kann nur das Büro ändern.");
  if (e.status === "freigegeben") throw new OvertimeError(409, "Der Eintrag ist schon freigegeben und lässt sich nicht mehr ändern.");
  return e;
}

/** Eigenen Eintrag ändern. Ein abgelehnter Eintrag wird dadurch wieder offen. */
export function updateEntry(db: Db, user: AppUser, id: string, b: EntryInput) {
  checkDate(b);
  return tx(db, async (c) => {
    await lockAccount(c, user.id);
    const old = await requireEditable(c, id, user.id);
    if (old.kind !== b.kind) throw new OvertimeError(400, "Überstunden und Freizeit lassen sich nicht umwandeln. Bitte neu eintragen.");
    if (b.kind === "freizeit") await requireBalance(c, user.id, b.minutes);
    const customer = b.kind === "ueberstunden" ? b.customerName : null;
    await c.query(
      `UPDATE overtime SET work_date = $2, minutes = $3, customer_name = $4, hiw_kundnr = $5, note = $6,
         status = 'offen', decided_by = NULL, decided_at = NULL, reject_reason = NULL, version = version + 1 WHERE id = $1`,
      [id, b.date, b.minutes, customer, customer ? b.hiwKundnr ?? null : null, b.note]);
    return findEntry(c, id);
  });
}

export function deleteEntry(db: Db, user: AppUser, id: string) {
  return tx(db, async (c) => {
    await lockAccount(c, user.id);
    await requireEditable(c, id, user.id);
    await c.query("DELETE FROM overtime WHERE id = $1", [id]);
  });
}

export interface Decision {
  status: "freigegeben" | "abgelehnt";
  reason: string | null;
  version: number;
}

/** Freigeben oder ablehnen; auch eine frühere Entscheidung lässt sich so korrigieren. */
export function decide(db: Db, user: AppUser, id: string, b: Decision) {
  if (!canApprove(user)) throw new OvertimeError(403, "Keine Berechtigung");
  if (b.status === "abgelehnt" && !b.reason) throw new OvertimeError(400, "Bitte einen Grund für die Ablehnung angeben");
  return tx(db, async (c) => {
    const { userId } = await findEntry(c, id);
    await lockAccount(c, userId);
    const e = await findEntry(c, id);
    requireOvertimeOnly(e);
    if (e.createdById !== e.userId || e.kind === "anfangsstand") throw new OvertimeError(409, "Dieser Eintrag ist eine Buchung und braucht keine Freigabe.");
    if (e.userId === user.id && user.role !== "admin") throw new OvertimeError(403, "Eigene Einträge muss jemand anderes freigeben.");
    if (e.version !== b.version) throw new OvertimeError(409, "Der Eintrag wurde inzwischen geändert. Bitte neu laden.");
    if (e.status === b.status && b.status === "freigegeben") return e;
    if (e.kind === "freizeit" && b.status === "freigegeben") await requireBalance(c, e.userId, e.minutes);
    await c.query(
      `UPDATE overtime SET status = $2, reject_reason = $3, decided_by = $4, decided_at = now(), version = version + 1 WHERE id = $1`,
      [id, b.status, b.status === "abgelehnt" ? b.reason : null, user.id]);
    return findEntry(c, id);
  });
}

/** Das Büro bucht Freizeit direkt; sie zählt sofort. */
export function bookTimeOff(db: Db, user: AppUser, b: { userId: string; date: string; minutes: number; note: string | null }, id?: string): Promise<Created> {
  return tx(db, async (c) => {
    // Kennung aus der Datenbank vergleichen: Postgres nimmt sie auch in anderer Schreibweise an
    const { userId } = await accountOf(c, b.userId);
    if (userId === user.id && user.role !== "admin") throw new OvertimeError(403, "Eigene Freizeit bitte beantragen.");
    await lockAccount(c, userId);
    const old = await savedBefore(c, id, user);
    if (old) return old;
    await requireBalance(c, userId, b.minutes);
    const r = await c.query(
      `INSERT INTO overtime (id, user_id, created_by, kind, work_date, minutes, note, status, decided_by, decided_at)
       VALUES (COALESCE($6, gen_random_uuid()), $1, $2, 'freizeit', $3, $4, $5, 'freigegeben', $2, now()) RETURNING id`,
      [userId, user.id, b.date, b.minutes, b.note, id ?? null]);
    return { entry: await findEntry(c, r.rows[0].id), repeated: false };
  });
}

/** Buchung des Büros zurücknehmen */
export async function deleteBooking(db: Db, user: AppUser, id: string) {
  const e = await findEntry(db, id);
  requireOvertimeOnly(e);
  if (e.kind !== "freizeit" || e.createdById === e.userId) throw new OvertimeError(409, "Das ist keine Buchung des Büros.");
  if (e.userId === user.id && user.role !== "admin") throw new OvertimeError(403, "Eigene Buchungen kann nur jemand anderes löschen.");
  await db.query("DELETE FROM overtime WHERE id = $1", [id]);
}

/** Überstunden, die ein Mitarbeiter beim Start der App schon hatte */
export async function setStart(db: Db, user: AppUser, account: string, minutes: number) {
  const { userId } = await accountOf(db, account);
  if (userId === user.id && user.role !== "admin") throw new OvertimeError(403, "Den eigenen Anfangsstand muss jemand anderes eintragen.");
  await db.query(
    `INSERT INTO overtime (user_id, created_by, kind, work_date, minutes, status, decided_by, decided_at)
     VALUES ($1, $2, 'anfangsstand', $3, $4, 'freigegeben', $2, now())
     ON CONFLICT (user_id) WHERE kind = 'anfangsstand'
     DO UPDATE SET minutes = $4, created_by = $2, decided_by = $2, decided_at = now(), version = overtime.version + 1`,
    [userId, user.id, berlinDay(new Date()), minutes]);
  return accountOf(db, userId);
}
