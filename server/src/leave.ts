import type { PoolClient } from "pg";
import type { AppUser } from "./auth.js";
import { tx, type Db } from "./db.js";
import {
  accountOf, countDays, minutesOf, yearOf,
  type LeaveAccount, type LeaveBlock, type LeaveKind, type LeavePeriod, type LeavePerson, type LeaveStatus,
} from "./leave-days.js";
import { accountOf as overtimeOf, berlinDay, dateText, durationText } from "./overtime.js";
import { takenId } from "./repeats.js";

export class LeaveError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

export interface LeaveRow extends LeavePeriod {
  id: string;
  userId: string;
  userName: string;
  kind: LeaveKind;
  note: string | null;
  status: LeaveStatus;
  /** genehmigt, der Mitarbeiter möchte stornieren */
  cancelRequested: boolean;
  rejectReason: string | null;
  createdById: string;
  createdAt: Date;
  decidedByName: string | null;
  version: number;
  /** Arbeitstage ohne Feiertage, freie Tage und Betriebsferien */
  days: number;
  /** nur beim Abbau von Überstunden: geht vom Stundenkonto ab */
  overtimeMinutes: number | null;
}

export interface LeaveInput extends LeavePeriod {
  kind: LeaveKind;
  note: string | null;
}

export const kindText: Record<LeaveKind, string> = {
  urlaub: "Erholungsurlaub", ueberstunden: "Überstunden abbauen", sonderurlaub: "Sonderurlaub", unbezahlt: "Unbezahlt frei",
};

const isAdmin = (u: AppUser) => u.role === "admin";
/** Urlaub, Sonderurlaub und unbezahlte Tage: Chef oder eingeschalteter Stellvertreter */
export const approvesLeave = (u: AppUser) => isAdmin(u) || u.canApproveLeave;
/** Überstunden abbauen: Werkstattleiter, Buchhaltung oder Chef, einer reicht */
export const approvesTimeOff = (u: AppUser) => approvesLeave(u) || u.canApproveOvertime || u.canBookTimeOff;
export const managesLeave = (u: AppUser) => isAdmin(u) || u.canManageLeave;

const approvesKind = (u: AppUser, kind: LeaveKind) => (kind === "ueberstunden" ? approvesTimeOff(u) : approvesLeave(u));
/** Eigene Anträge genehmigt nur der Chef selbst, sonst entscheidet immer jemand anderes */
export const mayDecide = (u: AppUser, r: Pick<LeaveRow, "userId" | "kind">) =>
  isAdmin(u) || (r.userId !== u.id && approvesKind(u, r.kind));

/** „12,5 Tage“ */
export const daysText = (n: number) =>
  `${n < 0 ? "−" : ""}${String(Math.abs(Math.round(n * 100) / 100)).replace(".", ",")} ${Math.abs(n) === 1 ? "Tag" : "Tage"}`;
export const periodText = (q: Pick<LeavePeriod, "from" | "to">) =>
  q.from === q.to ? dateText(q.from) : `${dateText(q.from)} bis ${dateText(q.to)}`;
/** „5 Tage“ oder beim Abbau von Überstunden „16 Std.“ */
export const amountText = (r: Pick<LeaveRow, "days" | "overtimeMinutes">) =>
  r.overtimeMinutes === null ? daysText(r.days) : durationText(r.overtimeMinutes);

const today = () => berlinDay(new Date());
type Conn = Db | PoolClient;

// ---------- Laden ----------

/** Mitarbeiter mit allem, was zum Rechnen nötig ist, und alle Betriebsferien und Sperrzeiten */
export interface LeaveBook {
  people: Map<string, LeavePerson>;
  blocks: LeaveBlock[];
}

const isoDay = (column: string) => `to_char(${column}, 'YYYY-MM-DD')`;

export async function blocksOf(db: Conn): Promise<LeaveBlock[]> {
  return (await db.query<LeaveBlock>(
    `SELECT id, kind, name, ${isoDay("from_date")} AS "from", ${isoDay("to_date")} AS "to" FROM leave_blocks ORDER BY from_date, name`)).rows;
}

/** Ohne `userId` alle Mitarbeiter, sortiert nach Namen */
export async function loadBook(db: Conn, userId?: string): Promise<LeaveBook> {
  // Nacheinander: In einer Transaktion gibt es nur eine Verbindung
  const rows = async <T extends object>(sql: string) => (await db.query<T & { userId: string }>(sql, [userId ?? null])).rows;
  const mine = "($1::uuid IS NULL OR user_id = $1)";
  const users = await rows<Pick<LeavePerson, "userName" | "active" | "entryDate" | "exitDate">>(
    `SELECT id AS "userId", display_name AS "userName", active, ${isoDay("entry_date")} AS "entryDate", ${isoDay("exit_date")} AS "exitDate"
     FROM users WHERE $1::uuid IS NULL OR id = $1 ORDER BY display_name`);
  const people = new Map(users.map((u): [string, LeavePerson] =>
    [u.userId, { ...u, years: [], workdays: [], corrections: [], requests: [], timeOff: {} }]));

  for (const { userId: id, ...y } of await rows<LeavePerson["years"][number]>(
    `SELECT user_id AS "userId", year, claim::float8, carry::float8 FROM leave_years WHERE ${mine}`)) people.get(id)?.years.push(y);
  for (const { userId: id, ...w } of await rows<LeavePerson["workdays"][number]>(
    `SELECT user_id AS "userId", ${isoDay("valid_from")} AS "from", days FROM leave_workdays WHERE ${mine} ORDER BY valid_from`)) people.get(id)?.workdays.push(w);
  for (const { userId: id, ...c } of await rows<LeavePerson["corrections"][number]>(
    `SELECT user_id AS "userId", year, days::float8 FROM leave_corrections WHERE ${mine}`)) people.get(id)?.corrections.push(c);
  for (const { userId: id, ...q } of await rows<LeavePerson["requests"][number]>(
    `SELECT user_id AS "userId", kind, ${isoDay("from_date")} AS "from", ${isoDay("to_date")} AS "to", portion, minutes,
       first_half AS "firstHalf", last_half AS "lastHalf", status
     FROM leave_requests WHERE ${mine} AND status IN ('offen', 'genehmigt')`)) people.get(id)?.requests.push(q);
  for (const t of await rows<{ date: string; minutes: number }>(
    `SELECT user_id AS "userId", ${isoDay("work_date")} AS date, sum(minutes)::int AS minutes FROM overtime
     WHERE ${mine} AND leave_request_id IS NOT NULL GROUP BY 1, 2`)) {
    const p = people.get(t.userId);
    if (p) p.timeOff[t.date] = t.minutes;
  }
  return { people, blocks: await blocksOf(db) };
}

async function personOf(db: Conn, userId: string) {
  const { people, blocks } = await loadBook(db, userId);
  const person = [...people.values()][0];
  if (!person) throw new LeaveError(404, "Mitarbeiter nicht gefunden");
  return { person, blocks };
}

/** `booked`: schon vom Stundenkonto abgezogen */
type StoredRow = Omit<LeaveRow, "days" | "overtimeMinutes"> & { booked: number | null };
const select = `SELECT r.id, r.user_id AS "userId", u.display_name AS "userName", r.kind,
  ${isoDay("r.from_date")} AS "from", ${isoDay("r.to_date")} AS "to", r.portion, r.minutes, r.first_half AS "firstHalf",
  r.last_half AS "lastHalf", r.note, r.status, r.cancel_requested AS "cancelRequested", r.reject_reason AS "rejectReason",
  r.created_by AS "createdById", r.created_at AS "createdAt", d.display_name AS "decidedByName", r.version,
  (SELECT sum(minutes)::int FROM overtime WHERE leave_request_id = r.id) AS booked
  FROM leave_requests r JOIN users u ON u.id = r.user_id LEFT JOIN users d ON d.id = r.decided_by`;

function withDays({ booked, ...row }: StoredRow, person: LeavePerson, blocks: LeaveBlock[]): LeaveRow {
  const c = countDays(person, blocks, row);
  return { ...row, days: c.total, overtimeMinutes: row.kind === "ueberstunden" ? booked ?? minutesOf(c) : null };
}

async function findRow(db: Conn, id: string): Promise<StoredRow> {
  const row = (await db.query<StoredRow>(`${select} WHERE r.id = $1`, [id])).rows[0];
  if (!row) throw new LeaveError(404, "Antrag nicht gefunden");
  return row;
}

export async function findRequest(db: Conn, id: string): Promise<LeaveRow> {
  const row = await findRow(db, id);
  const { person, blocks } = await personOf(db, row.userId);
  return withDays(row, person, blocks);
}

async function requests(db: Db, where: string, params: unknown[]): Promise<LeaveRow[]> {
  const rows = (await db.query<StoredRow>(`${select} ${where}`, params)).rows;
  if (!rows.length) return [];
  const { people, blocks } = await loadBook(db);
  return rows.map((r) => withDays(r, people.get(r.userId)!, blocks));
}

const requestsOf = (db: Db, userId: string) => requests(db, "WHERE r.user_id = $1 ORDER BY r.from_date DESC, r.created_at DESC LIMIT 500", [userId]);

/** Offene Anträge und Stornierungen, über die dieser Benutzer entscheiden darf */
export async function openLeaveFor(db: Db, user: AppUser): Promise<Pick<LeaveRow, "id" | "userId" | "userName" | "kind">[]> {
  if (!approvesTimeOff(user)) return [];
  const rows = (await db.query<StoredRow>(`${select} WHERE r.status = 'offen' OR r.cancel_requested`)).rows;
  return rows.filter((r) => mayDecide(user, r));
}

export async function requestsFor(db: Db, user: AppUser) {
  const open = await requests(db, "WHERE r.status = 'offen' OR r.cancel_requested ORDER BY r.from_date, r.created_at", []);
  const decided = await requests(db,
    "WHERE r.decided_at IS NOT NULL AND r.status <> 'offen' AND NOT r.cancel_requested ORDER BY r.decided_at DESC LIMIT 100", []);
  return { open: open.filter((r) => mayDecide(user, r)), decided: decided.filter((r) => mayDecide(user, r)) };
}

export interface LogEntry {
  date: Date;
  actorName: string;
  text: string;
}

async function logOf(db: Db, where: string, params: unknown[]): Promise<LogEntry[]> {
  return (await db.query<LogEntry>(
    `SELECT l.created_at AS date, COALESCE(u.display_name, 'App') AS "actorName", l.text
     FROM leave_log l LEFT JOIN users u ON u.id = l.actor_id WHERE ${where} ORDER BY l.id DESC LIMIT 300`, params)).rows;
}

const log = (db: Conn, e: { userId?: string; requestId?: string; actorId?: string; text: string }) =>
  db.query("INSERT INTO leave_log (user_id, request_id, actor_id, text) VALUES ($1, $2, $3, $4)",
    [e.userId ?? null, e.requestId ?? null, e.actorId ?? null, e.text]);

// ---------- Konten ----------

export interface LeaveHours {
  /** Stand des Stundenkontos in Minuten */
  balance: number;
  /** beantragte Freizeit, noch nicht abgezogen */
  open: number;
}

async function hoursOf(db: Conn, person: LeavePerson, blocks: LeaveBlock[]): Promise<LeaveHours> {
  const o = await overtimeOf(db, person.userId);
  const open = person.requests.filter((q) => q.kind === "ueberstunden" && q.status === "offen")
    .reduce((n, q) => n + minutesOf(countDays(person, blocks, q)), 0);
  return { balance: o.balance, open: o.openTimeOff + open };
}

export interface LeaveAccountRow extends LeaveAccount {
  userId: string;
  userName: string;
  hours: LeaveHours;
}

async function accountRow(db: Conn, p: LeavePerson, blocks: LeaveBlock[], year: number): Promise<LeaveAccountRow> {
  return { userId: p.userId, userName: p.userName, ...accountOf(p, blocks, year, today()), hours: await hoursOf(db, p, blocks) };
}

/** Konten aller aktiven Mitarbeiter, gesperrte nur mit Urlaub in diesem Jahr */
export async function accountRows(db: Db, year: number) {
  const { people, blocks } = await loadBook(db);
  const list = [...people.values()].filter((p) => p.active || p.requests.some((q) => yearOf(q.from) <= year && yearOf(q.to) >= year));
  return Promise.all(list.map((p) => accountRow(db, p, blocks, year)));
}

export async function overview(db: Db, userId: string, year: number) {
  const { person, blocks } = await personOf(db, userId);
  return { account: await accountRow(db, person, blocks, year), requests: await requestsOf(db, person.userId) };
}

export async function accountDetail(db: Db, userId: string, year: number) {
  const { person, blocks } = await personOf(db, userId);
  const own = person.years.find((y) => y.year === year);
  return {
    account: await accountRow(db, person, blocks, year),
    master: {
      claim: own?.claim ?? null, carry: own?.carry ?? null,
      days: person.workdays.at(-1)?.days ?? [1, 2, 3, 4, 5], daysFrom: person.workdays.at(-1)?.from ?? null,
      entryDate: person.entryDate, exitDate: person.exitDate,
    },
    requests: await requestsOf(db, person.userId),
    log: await logOf(db, "l.user_id = $1", [person.userId]),
  };
}

/** Sperrt das Konto bis zum Ende der Transaktion; dieselbe Sperre benutzt das Stundenkonto */
const lock = (c: PoolClient, userId: string) => c.query("SELECT 1 FROM users WHERE id = $1 FOR UPDATE", [userId]);

export interface AccountInput {
  year: number;
  claim: number;
  /** null = Rest des Vorjahres */
  carry: number | null;
  days: number[];
  /** Neue Arbeitstage gelten ab diesem Tag, früherer Urlaub bleibt unverändert */
  daysFrom: string;
  entryDate: string | null;
  exitDate: string | null;
  correction: number;
  reason: string | null;
}

const WEEKDAYS = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"];
const num = (n: number | null) => (n === null ? "automatisch" : String(n).replace(".", ","));

/** `correctionId`: Kennung der Korrektur aus der App, damit wiederholtes Senden sie nicht doppelt bucht */
export function saveAccount(db: Db, actor: AppUser, account: string, b: AccountInput, correctionId?: string) {
  if (b.correction && !b.reason) throw new LeaveError(400, "Eine Korrektur braucht einen Grund.");
  if (b.entryDate && b.exitDate && b.exitDate < b.entryDate) throw new LeaveError(400, "Der Austritt liegt vor dem Eintritt.");
  return tx(db, async (c) => {
    const { userId } = (await personOf(c, account)).person;
    if (userId === actor.id && !isAdmin(actor)) throw new LeaveError(403, "Das eigene Urlaubskonto muss jemand anderes ändern.");
    await lock(c, userId);
    const { person: p } = await personOf(c, userId);
    const changes: string[] = [];
    const old = p.years.find((y) => y.year === b.year);
    if (old?.claim !== b.claim) changes.push(`Anspruch ${b.year}: ${old ? `${num(old.claim)} → ` : ""}${num(b.claim)}`);
    if ((old?.carry ?? null) !== b.carry) changes.push(`Übertrag aus ${b.year - 1}: ${num(old?.carry ?? null)} → ${num(b.carry)}`);
    if (changes.length) {
      await c.query(
        `INSERT INTO leave_years (user_id, year, claim, carry) VALUES ($1, $2, $3, $4)
         ON CONFLICT (user_id, year) DO UPDATE SET claim = $3, carry = $4`, [userId, b.year, b.claim, b.carry]);
    }
    const days = [...new Set(b.days)].sort();
    if (days.join() !== (p.workdays.at(-1)?.days ?? [1, 2, 3, 4, 5]).join()) {
      const last = p.workdays.at(-1);
      if (last && b.daysFrom < last.from) {
        throw new LeaveError(400, `Die Arbeitstage wurden schon zum ${dateText(last.from)} geändert. Bitte ein späteres Datum wählen.`);
      }
      await c.query(
        `INSERT INTO leave_workdays (user_id, valid_from, days) VALUES ($1, $2, $3)
         ON CONFLICT (user_id, valid_from) DO UPDATE SET days = $3`, [userId, b.daysFrom, days]);
      changes.push(`Arbeitstage ab ${dateText(b.daysFrom)}: ${days.map((d) => WEEKDAYS[d - 1]).join(", ")}`);
    }
    const date = (d: string | null) => (d ? dateText(d) : "leer");
    if (p.entryDate !== b.entryDate) changes.push(`Eintritt: ${date(b.entryDate)}`);
    if (p.exitDate !== b.exitDate) changes.push(`Austritt: ${date(b.exitDate)}`);
    await c.query("UPDATE users SET entry_date = $2, exit_date = $3 WHERE id = $1", [userId, b.entryDate, b.exitDate]);
    if (b.correction) {
      const added = await c.query(
        `INSERT INTO leave_corrections (id, user_id, year, days, reason, created_by) VALUES (COALESCE($6, gen_random_uuid()), $1, $2, $3, $4, $5)
         ON CONFLICT (id) DO NOTHING`,
        [userId, b.year, b.correction, b.reason, actor.id, correctionId ?? null]);
      // Beim ersten Versuch schon gebucht, nur die Antwort kam nicht an: nicht noch einmal
      if (added.rowCount) changes.push(`Korrektur ${b.year}: ${b.correction > 0 ? "+" : ""}${daysText(b.correction)}, ${b.reason}`);
    }
    for (const text of changes) await log(c, { userId, actorId: actor.id, text });
  });
}

// ---------- Beantragen ----------

export interface LeaveCheck {
  days: number;
  overtimeMinutes: number | null;
  freeDays: number;
  holidays: string[];
  closureDays: number;
  /** Rest je Jahr nach diesem Antrag, auch wenn alle offenen Anträge genehmigt werden; nur Erholungsurlaub */
  restAfter: { year: number; rest: number }[];
  /** Stundenkonto danach; nur beim Abbau von Überstunden */
  hoursAfter: number | null;
  /** Damit geht der Antrag nicht */
  stops: string[];
  /** Nur Hinweise */
  warnings: string[];
}

const overlaps = (a: Pick<LeavePeriod, "from" | "to">, b: Pick<LeavePeriod, "from" | "to">) => a.from <= b.to && a.to >= b.from;
/** Vormittag und Nachmittag desselben Tages vertragen sich */
const halvesFit = (a: LeavePeriod, b: LeavePeriod) =>
  a.from === a.to && b.from === b.to && [a.portion, b.portion].sort().join() === "nachmittag,vormittag";

/** Prüft einen Antrag, ohne ihn zu speichern. `backdate`: Die Buchhaltung darf Vergangenes nachtragen. */
export async function checkRequest(db: Conn, userId: string, b: LeaveInput, backdate: boolean): Promise<LeaveCheck> {
  const { person: p, blocks } = await personOf(db, userId);
  const c = countDays(p, blocks, b);
  const years = [...new Set(c.days.map((d) => yearOf(d.date)))];
  const r: LeaveCheck = {
    days: c.total, overtimeMinutes: b.kind === "ueberstunden" ? minutesOf(c) : null,
    freeDays: c.freeDays, holidays: c.holidays, closureDays: c.closureDays, restAfter: [], hoursAfter: null, stops: [], warnings: [],
  };
  if (b.from < today() && !backdate) r.stops.push("Der Zeitraum liegt in der Vergangenheit. Das trägt die Buchhaltung nach.");
  if (p.entryDate && b.from < p.entryDate) r.stops.push(`Der Zeitraum liegt vor dem Eintritt am ${dateText(p.entryDate)}.`);
  if (p.exitDate && b.to > p.exitDate) r.stops.push(`Der Zeitraum liegt nach dem Austritt am ${dateText(p.exitDate)}.`);
  for (const z of blocks) if (z.kind === "sperre" && overlaps(z, b)) r.stops.push(`Urlaubssperre: ${z.name}, ${periodText(z)}.`);
  const own = p.requests.find((q) => overlaps(q, b) && !halvesFit(q, b));
  if (own) r.stops.push(`Überschneidet sich mit dem Antrag ${periodText(own)} (${own.status}).`);
  if (!c.total) r.stops.push("In diesem Zeitraum liegt kein Arbeitstag.");

  if (b.kind === "urlaub") {
    for (const year of years) {
      const a = accountOf(p, blocks, year, today());
      const rest = a.rest - a.open - c.days.filter((d) => yearOf(d.date) === year).reduce((n, d) => n + d.value, 0);
      if (a.claim === null) r.stops.push(`Für ${year} ist noch kein Urlaubsanspruch eingetragen. Bitte die Buchhaltung ansprechen.`);
      else if (rest < 0) r.stops.push(`So viel Resturlaub ist ${year} nicht mehr frei. Verfügbar: ${daysText(a.rest - a.open)}.`);
      r.restAfter.push({ year, rest });
    }
  }
  if (r.overtimeMinutes !== null) {
    const h = await hoursOf(db, p, blocks);
    r.hoursAfter = h.balance - h.open - r.overtimeMinutes;
    if (r.hoursAfter < 0) r.stops.push(`So viel ist nicht auf dem Stundenkonto. Verfügbar: ${durationText(h.balance - h.open)}.`);
  }
  const others = await colleagues(db, p.userId, b);
  if (others.length) r.warnings.push(`${listText(others)} ${others.length > 1 ? "sind" : "ist"} in dieser Zeit auch nicht da.`);
  return r;
}

const listText = (names: string[]) => (names.length > 1 ? `${names.slice(0, -1).join(", ")} und ${names.at(-1)}` : names[0] ?? "");

async function colleagues(db: Conn, userId: string, b: Pick<LeavePeriod, "from" | "to">) {
  return (await db.query<{ name: string }>(
    `SELECT DISTINCT u.display_name AS name FROM leave_requests r JOIN users u ON u.id = r.user_id
     WHERE r.status = 'genehmigt' AND r.user_id <> $1 AND r.from_date <= $3 AND r.to_date >= $2 ORDER BY 1`, [userId, b.from, b.to])).rows.map((x) => x.name);
}

/**
 * Antrag speichern. `forUser`: Die Buchhaltung trägt für jemand anderen ein; vergangene Tage sind dann schon genommen
 * und zählen sofort, alles andere geht den normalen Weg. `id`: Kennung aus der App, siehe `repeats.ts`;
 * `repeated`: war schon gespeichert, nichts Neues entstanden.
 */
export function createRequest(
  db: Db, actor: AppUser, b: LeaveInput, forUser?: string, id?: string,
): Promise<{ request: LeaveRow; repeated: boolean }> {
  const backdate = managesLeave(actor);
  if (forUser && !backdate) throw new LeaveError(403, "Keine Berechtigung");
  return tx(db, async (c) => {
    const { userId } = (await personOf(c, forUser ?? actor.id)).person;
    await lock(c, userId);
    if (id && (await c.query("SELECT 1 FROM leave_requests WHERE id = $1", [id])).rowCount) {
      const request = await findRequest(c, id);
      if (request.createdById !== actor.id) throw takenId();
      return { request, repeated: true };
    }
    const check = await checkRequest(c, userId, b, backdate);
    if (check.stops.length) throw new LeaveError(409, check.stops[0]!);
    const r = await c.query<{ id: string }>(
      `INSERT INTO leave_requests (id, user_id, kind, from_date, to_date, portion, minutes, first_half, last_half, note, created_by)
       VALUES (COALESCE($11, gen_random_uuid()), $1, $2, $3, $4, $5, $6, $7, $8, $9, $10) RETURNING id`,
      [userId, b.kind, b.from, b.to, b.portion, b.minutes, b.firstHalf, b.lastHalf, b.note, actor.id, id ?? null]);
    const requestId = r.rows[0]!.id;
    const foreign = userId !== actor.id;
    await log(c, { userId, requestId, actorId: actor.id, text: `${kindText[b.kind]} ${periodText(b)} ${foreign ? "eingetragen" : "beantragt"}` });
    const row = await findRequest(c, requestId);
    if (foreign && b.to < today()) await approve(c, actor, row, "nachgetragen");
    return { request: await findRequest(c, requestId), repeated: false };
  });
}

// ---------- Entscheiden ----------

/** Genehmigen: prüft das Konto noch einmal und bucht beim Abbau von Überstunden die Stunden ab */
async function approve(c: PoolClient, actor: AppUser, r: LeaveRow, text: string) {
  const { person: p, blocks } = await personOf(c, r.userId);
  const counted = countDays(p, blocks, r);
  if (!counted.total) throw new LeaveError(409, "In diesem Zeitraum liegt kein Arbeitstag mehr. Bitte ablehnen.");
  if (r.kind === "urlaub") {
    for (const year of new Set(counted.days.map((d) => yearOf(d.date)))) {
      const a = accountOf(p, blocks, year, today());
      const need = counted.days.filter((d) => yearOf(d.date) === year).reduce((n, d) => n + d.value, 0);
      if (need > a.rest) throw new LeaveError(409, `So viel Resturlaub ist ${year} nicht mehr da. Aktueller Rest: ${daysText(a.rest)}.`);
    }
  }
  if (r.kind === "ueberstunden") {
    const { balance } = await overtimeOf(c, r.userId);
    if (minutesOf(counted) > balance) throw new LeaveError(409, `So viel ist nicht auf dem Stundenkonto. Aktueller Stand: ${durationText(balance)}`);
    for (const d of counted.days) {
      await c.query(
        `INSERT INTO overtime (user_id, created_by, kind, work_date, minutes, note, status, decided_by, decided_at, leave_request_id)
         VALUES ($1, $2, 'freizeit', $3, $4, 'Antrag unter „Urlaub“', 'freigegeben', $2, now(), $5)`,
        [r.userId, actor.id, d.date, minutesOf({ ...counted, total: d.value }), r.id]);
    }
  }
  await setStatus(c, actor, r.id, "genehmigt", null);
  await log(c, { userId: r.userId, requestId: r.id, actorId: actor.id, text: `${kindText[r.kind]} ${periodText(r)} ${text}` });
}

const setStatus = (c: PoolClient, actor: AppUser, id: string, status: LeaveStatus, reason: string | null) => c.query(
  `UPDATE leave_requests SET status = $2, reject_reason = $3, cancel_requested = false, decided_by = $4, decided_at = now(),
     version = version + 1 WHERE id = $1`, [id, status, reason, actor.id]);

/** Sperrt Konto und Antrag und liefert den aktuellen Stand */
async function lockRequest(c: PoolClient, id: string) {
  await lock(c, (await findRow(c, id)).userId);
  return findRequest(c, id);
}

export interface LeaveDecision {
  /**
   * offener Antrag: genehmigt oder abgelehnt (mit Grund).
   * Stornierung gewünscht: storniert oder abgelehnt (mit Grund, der Urlaub bleibt dann genehmigt).
   * genehmigter Antrag: storniert (mit Grund, außer beim eigenen).
   */
  status: "genehmigt" | "abgelehnt" | "storniert";
  reason: string | null;
  version: number;
}

export function decideRequest(db: Db, actor: AppUser, id: string, b: LeaveDecision) {
  return tx(db, async (c) => {
    const r = await lockRequest(c, id);
    if (!approvesKind(actor, r.kind)) throw new LeaveError(403, "Keine Berechtigung");
    if (!mayDecide(actor, r)) throw new LeaveError(403, "Über eigene Anträge entscheidet jemand anderes.");
    if (r.version !== b.version) throw new LeaveError(409, "Der Antrag wurde inzwischen geändert. Bitte neu laden.");
    const possible = r.cancelRequested ? ["storniert", "abgelehnt"] : r.status === "offen" ? ["genehmigt", "abgelehnt"] : r.status === "genehmigt" ? ["storniert"] : [];
    if (!possible.includes(b.status)) throw new LeaveError(409, "Dieser Antrag ist schon entschieden.");
    const own = r.userId === actor.id;
    if (!b.reason && (b.status === "abgelehnt" || (b.status === "storniert" && !r.cancelRequested && !own))) {
      throw new LeaveError(400, "Bitte einen Grund angeben");
    }
    const name = `${kindText[r.kind]} ${periodText(r)}`;
    if (b.status === "genehmigt") {
      await approve(c, actor, r, "genehmigt");
    } else if (b.status === "storniert") {
      await c.query("DELETE FROM overtime WHERE leave_request_id = $1", [id]);
      await setStatus(c, actor, id, "storniert", b.reason);
      await log(c, { userId: r.userId, requestId: id, actorId: actor.id, text: `${name} storniert${b.reason ? `: ${b.reason}` : ""}` });
    } else {
      await setStatus(c, actor, id, r.cancelRequested ? "genehmigt" : "abgelehnt", b.reason);
      await log(c, { userId: r.userId, requestId: id, actorId: actor.id, text: `${name}: ${r.cancelRequested ? "Stornierung " : ""}abgelehnt, ${b.reason}` });
    }
    return { before: r, after: await findRequest(c, id) };
  });
}

async function ownRequest(c: PoolClient, actor: AppUser, id: string) {
  const r = await lockRequest(c, id);
  if (r.userId !== actor.id) throw new LeaveError(404, "Antrag nicht gefunden");
  return r;
}

/** Offenen Antrag oder eine gewünschte Stornierung zurückziehen */
export function withdraw(db: Db, actor: AppUser, id: string) {
  return tx(db, async (c) => {
    const r = await ownRequest(c, actor, id);
    if (r.status !== "offen" && !r.cancelRequested) throw new LeaveError(409, "Dieser Antrag ist schon entschieden.");
    await c.query(
      `UPDATE leave_requests SET status = $2, cancel_requested = false, version = version + 1 WHERE id = $1`,
      [id, r.cancelRequested ? "genehmigt" : "storniert"]);
    await log(c, { userId: r.userId, requestId: id, actorId: actor.id, text: `${kindText[r.kind]} ${periodText(r)}: ${r.cancelRequested ? "Stornierung" : "Antrag"} zurückgezogen` });
    return findRequest(c, id);
  });
}

/** Genehmigte freie Tage zurückgeben; das bestätigt, wer sie genehmigen darf */
export function requestCancel(db: Db, actor: AppUser, id: string) {
  return tx(db, async (c) => {
    const r = await ownRequest(c, actor, id);
    if (r.status !== "genehmigt" || r.cancelRequested) throw new LeaveError(409, "Dieser Antrag lässt sich nicht stornieren.");
    if (r.from <= today()) throw new LeaveError(409, "Die freien Tage haben schon begonnen. Bitte sprich mit dem Chef.");
    await c.query("UPDATE leave_requests SET cancel_requested = true, reject_reason = NULL, version = version + 1 WHERE id = $1", [id]);
    await log(c, { userId: r.userId, requestId: id, actorId: actor.id, text: `${kindText[r.kind]} ${periodText(r)}: Stornierung gewünscht` });
    return findRequest(c, id);
  });
}

// ---------- Ansehen ----------

/** Antrag mit Verlauf und allem, was für die Entscheidung wichtig ist */
export async function requestDetail(db: Db, user: AppUser, id: string) {
  const request = await findRequest(db, id);
  const decides = mayDecide(user, request);
  const own = request.userId === user.id;
  if (!own && !decides && !managesLeave(user)) throw new LeaveError(404, "Antrag nicht gefunden");
  const { person, blocks } = await personOf(db, request.userId);
  const counted = countDays(person, blocks, request);
  // Was passiert mit dem Konto, wenn zugestimmt wird?
  const sign = request.status === "offen" ? -1 : request.cancelRequested ? 1 : 0;
  const rests = sign && request.kind === "urlaub"
    ? [...new Set(counted.days.map((d) => yearOf(d.date)))].map((year) => {
      const { rest } = accountOf(person, blocks, year, today());
      return { year, before: rest, after: rest + sign * counted.days.filter((d) => yearOf(d.date) === year).reduce((n, d) => n + d.value, 0) };
    }) : [];
  const { balance } = await overtimeOf(db, person.userId);
  return {
    request, own, mayDecide: decides,
    mayWithdraw: own && (request.status === "offen" || request.cancelRequested),
    mayRequestCancel: own && !decides && request.status === "genehmigt" && !request.cancelRequested && request.from > today(),
    freeDays: counted.freeDays, holidays: counted.holidays, closureDays: counted.closureDays,
    rests, hours: sign && request.overtimeMinutes !== null ? { before: balance, after: balance + sign * request.overtimeMinutes } : null,
    colleagues: decides ? await colleagues(db, request.userId, request) : [],
    log: await logOf(db, "l.request_id = $1", [id]),
  };
}

export interface Absence {
  id: string;
  userId: string;
  userName: string;
  from: string;
  to: string;
  portion: LeavePeriod["portion"];
  firstHalf: boolean;
  lastHalf: boolean;
  status: LeaveStatus;
  /** null = nur „nicht da“; die Art sehen man selbst, wer entscheidet und die Buchhaltung */
  kind: LeaveKind | null;
}

/** Wer ist wann nicht da? Offene Anträge sieht nur, wer sie gestellt hat oder darüber entscheidet. */
export async function absences(db: Db, user: AppUser, from: string, to: string): Promise<Absence[]> {
  const rows = (await db.query<StoredRow>(
    `${select} WHERE r.status IN ('offen', 'genehmigt') AND r.from_date <= $2 AND r.to_date >= $1 ORDER BY r.from_date, u.display_name`, [from, to])).rows;
  return rows.flatMap((r) => {
    const insider = r.userId === user.id || mayDecide(user, r) || managesLeave(user);
    if (r.status === "offen" && !insider) return [];
    return [{
      id: r.id, userId: r.userId, userName: r.userName, from: r.from, to: r.to, portion: r.portion,
      firstHalf: r.firstHalf, lastHalf: r.lastHalf, status: r.status, kind: insider ? r.kind : null,
    }];
  });
}

// ---------- Betriebsferien und Sperrzeiten ----------

const blockText = { ferien: "Betriebsferien", sperre: "Sperrzeit" };

export function addBlock(db: Db, actor: AppUser, b: Omit<LeaveBlock, "id">, id?: string) {
  return tx(db, async (c) => {
    const r = await c.query(
      `INSERT INTO leave_blocks (id, kind, name, from_date, to_date, created_by) VALUES (COALESCE($6, gen_random_uuid()), $1, $2, $3, $4, $5)
       ON CONFLICT (id) DO NOTHING`,
      [b.kind, b.name, b.from, b.to, actor.id, id ?? null]);
    if (!r.rowCount) return; // beim ersten Versuch schon gespeichert
    await log(c, { actorId: actor.id, text: `${blockText[b.kind]} „${b.name}“ ${periodText(b)} eingetragen` });
  });
}

export function removeBlock(db: Db, actor: AppUser, id: string) {
  return tx(db, async (c) => {
    const b = (await blocksOf(c)).find((x) => x.id === id.toLowerCase());
    if (!b) throw new LeaveError(404, "Eintrag nicht gefunden");
    await c.query("DELETE FROM leave_blocks WHERE id = $1", [id]);
    await log(c, { actorId: actor.id, text: `${blockText[b.kind]} „${b.name}“ ${periodText(b)} entfernt` });
  });
}

export const rulesLog = (db: Db) => logOf(db, "l.user_id IS NULL", []);

// ---------- Hinweis auf den Resturlaub ----------

/** Ab diesem Tag im Jahr erinnert die App an nicht beantragten Urlaub */
const REMIND_FROM = "10-01";

/**
 * Einmal im Herbst jeden mit nicht verplantem Urlaub erinnern und das im Verlauf festhalten: Ohne nachweisbaren Hinweis
 * des Arbeitgebers verfällt Urlaub nicht. Liefert, wer benachrichtigt werden muss.
 */
export async function dueReminders(db: Db, day = today()) {
  if (day.slice(5) < REMIND_FROM) return [];
  const year = yearOf(day);
  const { people, blocks } = await loadBook(db);
  const due: { userId: string; year: number; days: number; text: string }[] = [];
  for (const p of people.values()) {
    if (!p.active || (p.exitDate && p.exitDate < day)) continue;
    const a = accountOf(p, blocks, year, day);
    const days = a.rest - a.open;
    if (a.claim === null || days <= 0) continue;
    const text = `Du hast ${year} noch ${daysText(days)} Urlaub übrig. Bitte beantrage ihn und nimm ihn bis zum 31.12.${year}, sonst kann er verfallen.`;
    const added = await tx(db, async (c) => {
      const r = await c.query("INSERT INTO leave_reminders (user_id, year, days) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING", [p.userId, year, days]);
      if (r.rowCount) await log(c, { userId: p.userId, text: `Hinweis verschickt: „${text}“` });
      return !!r.rowCount;
    });
    if (added) due.push({ userId: p.userId, year, days, text });
  }
  return due;
}
