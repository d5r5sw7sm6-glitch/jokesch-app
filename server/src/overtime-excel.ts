import ExcelJS from "exceljs";

export interface OvertimeRow {
  id: string;
  userId: string;
  userName: string;
  /** yyyy-MM-dd */
  date: string;
  minutes: number;
  customerName: string | null;
  hiwKundnr: number | null;
  note: string | null;
  status: "offen" | "freigegeben" | "abgelehnt";
  decidedByName: string | null;
  decidedAt: Date | null;
  rejectReason: string | null;
  version: number;
}

const HOURS = "0.00";
const DATE = "dd.mm.yyyy";
const hours = (minutes: number) => Math.round((minutes / 60) * 100) / 100;
const statusText = { offen: "Offen", freigegeben: "Freigegeben", abgelehnt: "Abgelehnt" };

/** Kalendertag in Deutschland als „yyyy-MM-dd“ */
export const berlinDay = (d: Date) => new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Berlin" }).format(d);

/** Excel-Datei mit allen Einträgen und einem zweiten Blatt mit der Summe je Mitarbeiter. */
export async function overtimeWorkbook(rows: OvertimeRow[]): Promise<Buffer> {
  const wb = new ExcelJS.Workbook();

  const list = wb.addWorksheet("Überstunden", { views: [{ state: "frozen", ySplit: 1 }] });
  list.columns = [
    { header: "Datum", key: "date", width: 12, style: { numFmt: DATE } },
    { header: "Mitarbeiter", key: "user", width: 24 },
    { header: "Stunden", key: "hours", width: 10, style: { numFmt: HOURS } },
    { header: "Kunde", key: "customer", width: 30 },
    { header: "HIW-Kundennr.", key: "kundnr", width: 15 },
    { header: "Tätigkeit", key: "note", width: 44 },
    { header: "Status", key: "status", width: 13 },
    { header: "Entschieden von", key: "by", width: 24 },
    { header: "Entschieden am", key: "at", width: 16, style: { numFmt: DATE } },
    { header: "Ablehnungsgrund", key: "reason", width: 34 },
  ];
  for (const r of rows) {
    list.addRow({
      date: new Date(`${r.date}T00:00:00Z`),
      user: r.userName,
      hours: hours(r.minutes),
      customer: r.customerName,
      kundnr: r.hiwKundnr,
      note: r.note,
      status: statusText[r.status],
      by: r.decidedByName,
      at: r.decidedAt ? new Date(`${berlinDay(r.decidedAt)}T00:00:00Z`) : null,
      reason: r.rejectReason,
    });
  }
  list.autoFilter = { from: "A1", to: { row: 1, column: list.columnCount } };

  const sums = wb.addWorksheet("Summe je Mitarbeiter", { views: [{ state: "frozen", ySplit: 1 }] });
  sums.columns = [
    { header: "Mitarbeiter", key: "user", width: 28 },
    { header: "Freigegeben (Std.)", key: "approved", width: 20, style: { numFmt: HOURS } },
    { header: "Noch offen (Std.)", key: "open", width: 20, style: { numFmt: HOURS } },
  ];
  const perUser = new Map<string, { user: string; approved: number; open: number }>();
  for (const r of rows) {
    const s = perUser.get(r.userId) ?? { user: r.userName, approved: 0, open: 0 };
    if (r.status === "freigegeben") s.approved += r.minutes;
    if (r.status === "offen") s.open += r.minutes;
    perUser.set(r.userId, s);
  }
  for (const s of [...perUser.values()].sort((a, b) => a.user.localeCompare(b.user, "de"))) {
    sums.addRow({ user: s.user, approved: hours(s.approved), open: hours(s.open) });
  }

  for (const ws of [list, sums]) ws.getRow(1).font = { bold: true };
  return Buffer.from(await wb.xlsx.writeBuffer());
}
