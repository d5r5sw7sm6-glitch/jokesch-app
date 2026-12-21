import ExcelJS from "exceljs";
import { berlinDay, dateText, type OvertimeAccount, type OvertimeRow } from "./overtime.js";

const HOURS = "0.00";
const DATE = "dd.mm.yyyy";
const hours = (minutes: number) => Math.round((minutes / 60) * 100) / 100;
const day = (s: string) => new Date(`${s}T00:00:00Z`);
const statusText = { offen: "Offen", freigegeben: "Freigegeben", abgelehnt: "Abgelehnt" };

/** Excel-Datei: Überstunden und Freizeit des Zeitraums, dazu der heutige Stand je Mitarbeiter. */
export async function overtimeWorkbook(rows: OvertimeRow[], accounts: OvertimeAccount[]): Promise<Buffer> {
  const wb = new ExcelJS.Workbook();
  const sheet = (name: string, columns: Partial<ExcelJS.Column>[]) => {
    const ws = wb.addWorksheet(name, { views: [{ state: "frozen", ySplit: 1 }] });
    ws.columns = columns;
    ws.autoFilter = { from: "A1", to: { row: 1, column: columns.length } };
    ws.getRow(1).font = { bold: true };
    return ws;
  };
  const decision: Partial<ExcelJS.Column>[] = [
    { header: "Status", key: "status", width: 13 },
    { header: "Entschieden von", key: "by", width: 24 },
    { header: "Entschieden am", key: "at", width: 16, style: { numFmt: DATE } },
    { header: "Ablehnungsgrund", key: "reason", width: 34 },
  ];
  const base = (r: OvertimeRow) => ({
    date: day(r.date),
    user: r.userName,
    hours: hours(r.minutes),
    note: r.note,
    status: statusText[r.status],
    by: r.decidedByName,
    at: r.decidedAt ? day(berlinDay(r.decidedAt)) : null,
    reason: r.rejectReason,
  });

  const overtime = sheet("Überstunden", [
    { header: "Datum", key: "date", width: 12, style: { numFmt: DATE } },
    { header: "Mitarbeiter", key: "user", width: 24 },
    { header: "Stunden", key: "hours", width: 10, style: { numFmt: HOURS } },
    { header: "Kunde", key: "customer", width: 30 },
    { header: "HIW-Kundennr.", key: "kundnr", width: 15 },
    { header: "Tätigkeit", key: "note", width: 44 },
    ...decision,
  ]);
  for (const r of rows.filter((r) => r.kind === "ueberstunden")) {
    overtime.addRow({ ...base(r), customer: r.customerName, kundnr: r.hiwKundnr });
  }

  const timeOff = sheet("Freizeit", [
    { header: "Datum", key: "date", width: 12, style: { numFmt: DATE } },
    { header: "Mitarbeiter", key: "user", width: 24 },
    { header: "Stunden", key: "hours", width: 10, style: { numFmt: HOURS } },
    { header: "Bemerkung", key: "note", width: 44 },
    { header: "Eingetragen von", key: "creator", width: 24 },
    ...decision,
  ]);
  for (const r of rows.filter((r) => r.kind === "freizeit")) timeOff.addRow({ ...base(r), creator: r.createdByName });

  const number = { numFmt: HOURS };
  const totals = sheet("Stand je Mitarbeiter", [
    { header: "Mitarbeiter", key: "user", width: 28 },
    { header: "Anfangsstand", key: "start", width: 15, style: number },
    { header: "Überstunden freigegeben", key: "plus", width: 26, style: number },
    { header: "Freizeit freigegeben", key: "minus", width: 22, style: number },
    { header: `Stand am ${dateText(berlinDay(new Date()))}`, key: "balance", width: 22, style: number },
    { header: "Überstunden offen", key: "openPlus", width: 20, style: number },
    { header: "Freizeit offen", key: "openMinus", width: 16, style: number },
  ]);
  for (const a of [...accounts].sort((x, y) => x.userName.localeCompare(y.userName, "de"))) {
    totals.addRow({
      user: a.userName,
      start: hours(a.startMinutes),
      plus: hours(a.overtimeMinutes),
      minus: hours(a.timeOffMinutes),
      balance: hours(a.balance),
      openPlus: hours(a.openOvertime),
      openMinus: hours(a.openTimeOff),
    });
  }
  return Buffer.from(await wb.xlsx.writeBuffer());
}
