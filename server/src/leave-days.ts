/** Rechnen mit Urlaubstagen: Feiertage NRW, Arbeitstage und Konten. Ohne Datenbank, Tage immer als „yyyy-MM-dd“. */

export type LeaveKind = "urlaub" | "ueberstunden" | "sonderurlaub" | "unbezahlt";
export type LeavePortion = "ganz" | "vormittag" | "nachmittag" | "stunden";
export type LeaveStatus = "offen" | "genehmigt" | "abgelehnt" | "storniert";

/** Ein Arbeitstag beim Abbau von Überstunden */
export const DAY_MINUTES = 480;

export interface LeavePeriod {
  from: string;
  to: string;
  portion: LeavePortion;
  /** nur bei „stunden“ */
  minutes: number | null;
  firstHalf: boolean;
  lastHalf: boolean;
}

export interface LeaveBlock {
  id: string;
  kind: "ferien" | "sperre";
  name: string;
  from: string;
  to: string;
}

/** Alles, was zum Rechnen für einen Mitarbeiter nötig ist */
export interface LeavePerson {
  userId: string;
  userName: string;
  active: boolean;
  entryDate: string | null;
  exitDate: string | null;
  years: { year: number; claim: number; carry: number | null }[];
  /** aufsteigend nach Datum */
  workdays: { from: string; days: number[] }[];
  corrections: { year: number; days: number }[];
  /** offene und genehmigte Anträge */
  requests: (LeavePeriod & { kind: LeaveKind; status: LeaveStatus })[];
  /** Tag → Minuten, die schon vom Stundenkonto abgegangen sind */
  timeOff: Record<string, number>;
}

export interface LeaveAccount {
  year: number;
  /** null = noch kein Anspruch eingetragen */
  claim: number | null;
  /** Der Anspruch stammt aus einem früheren Jahr und sollte geprüft werden */
  claimInherited: boolean;
  carry: number;
  /** Übertrag ist der Rest des Vorjahres und nicht von Hand eingetragen */
  carryAutomatic: boolean;
  corrections: number;
  taken: number;
  /** einschließlich Betriebsferien */
  planned: number;
  closureDays: number;
  /** beantragt, noch nicht abgezogen */
  open: number;
  rest: number;
}

export const yearOf = (day: string) => Number(day.slice(0, 4));

export function addDays(day: string, n: number) {
  const d = new Date(`${day}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + n);
  return d.toISOString().slice(0, 10);
}

export function eachDay(from: string, to: string) {
  const days: string[] = [];
  for (let d = from; d <= to; d = addDays(d, 1)) days.push(d);
  return days;
}

const holidayCache = new Map<number, Map<string, string>>();

/** Gesetzliche Feiertage in Nordrhein-Westfalen; Ostern nach der gregorianischen Osterformel */
export function holidays(year: number): Map<string, string> {
  const cached = holidayCache.get(year);
  if (cached) return cached;
  const a = year % 19, b = Math.floor(year / 100), c = year % 100;
  const g = Math.floor((b - Math.floor((b + 8) / 25) + 1) / 3);
  const h = (19 * a + b - Math.floor(b / 4) - g + 15) % 30;
  const l = (32 + 2 * (b % 4) + 2 * Math.floor(c / 4) - h - (c % 4)) % 7;
  const n = h + l - 7 * Math.floor((a + 11 * h + 22 * l) / 451) + 114;
  const pad = (x: number) => String(x).padStart(2, "0");
  const easter = `${year}-${pad(Math.floor(n / 31))}-${pad((n % 31) + 1)}`;
  const list = new Map<string, string>([
    [`${year}-01-01`, "Neujahr"],
    [addDays(easter, -2), "Karfreitag"],
    [addDays(easter, 1), "Ostermontag"],
    [`${year}-05-01`, "Tag der Arbeit"],
    [addDays(easter, 39), "Christi Himmelfahrt"],
    [addDays(easter, 50), "Pfingstmontag"],
    [addDays(easter, 60), "Fronleichnam"],
    [`${year}-10-03`, "Tag der Deutschen Einheit"],
    [`${year}-11-01`, "Allerheiligen"],
    [`${year}-12-25`, "1. Weihnachtstag"],
    [`${year}-12-26`, "2. Weihnachtstag"],
  ]);
  holidayCache.set(year, list);
  return list;
}

export const holidayName = (day: string) => holidays(yearOf(day)).get(day);

/** 1 = Montag … 7 = Sonntag */
const weekday = (day: string) => new Date(`${day}T00:00:00Z`).getUTCDay() || 7;

const isWorkday = (p: Pick<LeavePerson, "workdays">, day: string) =>
  (p.workdays.findLast((w) => w.from <= day)?.days ?? [1, 2, 3, 4, 5]).includes(weekday(day));

const employed = (p: LeavePerson, day: string) =>
  (!p.entryDate || day >= p.entryDate) && (!p.exitDate || day <= p.exitDate);

const inClosure = (blocks: LeaveBlock[], day: string) => blocks.some((b) => b.kind === "ferien" && b.from <= day && day <= b.to);

export interface CountedDays {
  days: { date: string; value: number }[];
  total: number;
  /** nicht gezählt: freie Wochentage, Feiertage, Betriebsferien */
  freeDays: number;
  holidays: string[];
  closureDays: number;
}

/** Arbeitstage eines Zeitraums ohne freie Wochentage, Feiertage und Betriebsferien */
export function countDays(p: LeavePerson, blocks: LeaveBlock[], q: LeavePeriod): CountedDays {
  const r: CountedDays = { days: [], total: 0, freeDays: 0, holidays: [], closureDays: 0 };
  for (const date of eachDay(q.from, q.to)) {
    const holiday = holidayName(date);
    if (!isWorkday(p, date)) r.freeDays++;
    else if (holiday) r.holidays.push(holiday);
    else if (inClosure(blocks, date)) r.closureDays++;
    else {
      const half = q.from === q.to
        ? q.portion === "vormittag" || q.portion === "nachmittag"
        : (q.firstHalf && date === q.from) || (q.lastHalf && date === q.to);
      const value = q.portion === "stunden" ? (q.minutes ?? 0) / DAY_MINUTES : half ? 0.5 : 1;
      r.days.push({ date, value });
      r.total += value;
    }
  }
  return r;
}

export const minutesOf = (c: CountedDays) => Math.round(c.total * DAY_MINUTES);

/** Urlaubskonto eines Jahres zum Stand `today` */
export function accountOf(p: LeavePerson, blocks: LeaveBlock[], year: number, today: string): LeaveAccount {
  const known = p.years.filter((y) => y.year <= year).sort((a, b) => b.year - a.year)[0];
  const own = known?.year === year ? known : undefined;
  let carry = own?.carry ?? 0;
  const carryAutomatic = own?.carry == null;
  // Erst wenn das Jahr begonnen hat, steht der Rest des Vorjahres fest
  if (carryAutomatic && year <= yearOf(today) && p.years.some((y) => y.year < year)) carry = accountOf(p, blocks, year - 1, today).rest;

  const a: LeaveAccount = {
    year, claim: known?.claim ?? null, claimInherited: !!known && !own, carry, carryAutomatic,
    corrections: p.corrections.filter((c) => c.year === year).reduce((n, c) => n + c.days, 0),
    taken: 0, planned: 0, closureDays: 0, open: 0, rest: 0,
  };
  for (const q of p.requests) {
    if (q.kind !== "urlaub" || yearOf(q.from) > year || yearOf(q.to) < year) continue;
    for (const d of countDays(p, blocks, q).days) {
      if (yearOf(d.date) !== year) continue;
      if (q.status === "offen") a.open += d.value;
      else if (q.status === "genehmigt") a[d.date < today ? "taken" : "planned"] += d.value;
    }
  }
  for (const date of closureDaysIn(blocks, year)) {
    if (!isWorkday(p, date) || !employed(p, date) || holidayName(date)) continue;
    // Wer hier schon Überstunden abbaut, verliert nicht noch einen Urlaubstag
    const value = Math.max(0, 1 - (p.timeOff[date] ?? 0) / DAY_MINUTES);
    a.closureDays += value;
    a[date < today ? "taken" : "planned"] += value;
  }
  a.rest = (a.claim ?? 0) + a.carry + a.corrections - a.taken - a.planned;
  return a;
}

/** Jeder Tag zählt einmal, auch wenn sich zwei Betriebsferien überschneiden */
function closureDaysIn(blocks: LeaveBlock[], year: number) {
  const first = `${year}-01-01`, last = `${year}-12-31`;
  const days = blocks.filter((b) => b.kind === "ferien" && b.from <= last && b.to >= first)
    .flatMap((b) => eachDay(b.from > first ? b.from : first, b.to < last ? b.to : last));
  return new Set(days);
}
