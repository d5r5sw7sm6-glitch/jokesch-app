import type { Db } from "./db.js";
import { esc } from "./html.js";
import type { Mail } from "./mail.js";
import { accountOf, dateText, durationText, type OvertimeRow } from "./overtime.js";

/** Empfänger: wer freigeben darf, die E-Mail eingeschaltet und eine Adresse hat (nicht für eigene Anträge, außer Admins). */
export async function recipients(db: Db, requesterId: string): Promise<string[]> {
  const r = await db.query(
    `SELECT DISTINCT email FROM users WHERE active AND notify_overtime AND COALESCE(email, '') <> ''
       AND (role = 'admin' OR (can_approve_overtime AND id <> $1))`, [requesterId]);
  return r.rows.map((x) => x.email as string);
}

/** Eckdaten eines Antrags für E-Mail und Freigabeseite */
export function facts(e: OvertimeRow, balance: number): [string, string][] {
  return [
    ["Datum", dateText(e.date)],
    ["Dauer", durationText(e.minutes)],
    ...(e.customerName ? [["Kunde", e.customerName] as [string, string]] : []),
    ...(e.note ? [[e.kind === "freizeit" ? "Bemerkung" : "Tätigkeit", e.note] as [string, string]] : []),
    ["Aktueller Stand", durationText(balance)],
  ];
}

export async function requestMail(db: Db, e: OvertimeRow, publicUrl: string | undefined): Promise<Omit<Mail, "to">> {
  const kind = e.kind === "freizeit" ? "Freizeit" : "Überstunden";
  const headline = `${e.userName} ${e.kind === "freizeit" ? "möchte Freizeit nehmen" : "hat Überstunden eingetragen"}`;
  const list = facts(e, (await accountOf(db, e.userId)).balance);
  const link = publicUrl ? `${publicUrl}/freigabe/${e.id}` : null;
  const hint = "Bitte öffne die Jokesch-App, um den Antrag zu entscheiden.";
  return {
    subject: `${kind}: ${e.userName}, ${durationText(e.minutes)} am ${dateText(e.date)}`,
    text: [headline, "", ...list.map(([k, v]) => `${k}: ${v}`), "", link ? `Ansehen und entscheiden: ${link}` : hint].join("\n"),
    html: `<!doctype html><html lang="de"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Arial,sans-serif;color:#0a0a0b">
<table role="presentation" align="center" width="100%" style="max-width:520px;background:#ffffff;border-radius:16px;padding:24px">
<tr><td colspan="2" style="font-size:20px;font-weight:bold;padding-bottom:16px">${esc(headline)}</td></tr>
${list.map(([k, v]) => `<tr><td style="padding:8px 12px 8px 0;color:#575d66;vertical-align:top">${esc(k)}</td><td style="padding:8px 0;text-align:right">${esc(v)}</td></tr>`).join("\n")}
<tr><td colspan="2" style="padding-top:20px">${link
      ? `<a href="${esc(link)}" style="display:block;background:#1c74b3;color:#ffffff;text-decoration:none;text-align:center;font-weight:bold;padding:14px;border-radius:24px">Antrag ansehen und entscheiden</a>`
      : hint}</td></tr></table></body></html>`,
  };
}
