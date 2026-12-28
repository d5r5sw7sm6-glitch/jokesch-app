import { type Booking, placeText, whenText, whereText } from "./booking.js";
import { COMPANY, OFFICE_EMAIL } from "./company.js";
import { esc } from "./html.js";
import type { Mail } from "./mail.js";

const FROM = "Jokesch";

interface Content {
  title: string;
  intro: string;
  facts: [string, string][];
  button?: { text: string; url: string };
  outro?: string;
}

function body(c: Content) {
  const text = [c.title, "", c.intro, "", ...c.facts.map(([k, v]) => `${k}: ${v}`),
    ...(c.button ? ["", `${c.button.text}: ${c.button.url}`] : []), ...(c.outro ? ["", c.outro] : [])].join("\n");
  const html = `<!doctype html><html lang="de"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Poppins,Arial,sans-serif;color:#0a0a0b">
<table role="presentation" align="center" width="100%" style="max-width:560px;background:#ffffff;border-radius:20px;padding:28px">
<tr><td colspan="2" style="font-size:22px;font-weight:bold;padding-bottom:10px">${esc(c.title)}</td></tr>
<tr><td colspan="2" style="padding-bottom:18px;line-height:1.5">${esc(c.intro)}</td></tr>
${c.facts.map(([k, v]) => `<tr><td style="padding:8px 16px 8px 0;color:#575d66;vertical-align:top;white-space:nowrap">${esc(k)}</td><td style="padding:8px 0;white-space:pre-line">${esc(v)}</td></tr>`).join("\n")}
${c.button ? `<tr><td colspan="2" style="padding-top:22px"><a href="${esc(c.button.url)}" style="display:inline-block;padding:13px 24px;border-radius:25px;background:#1c74b3;color:#ffffff;text-decoration:none;font-weight:bold">${esc(c.button.text)}</a></td></tr>` : ""}
${c.outro ? `<tr><td colspan="2" style="padding-top:22px;color:#575d66;line-height:1.5;white-space:pre-line">${esc(c.outro)}</td></tr>` : ""}</table></body></html>`;
  return { text, html };
}

const signature = `${COMPANY.name}, ${COMPANY.street}, ${COMPANY.city}\nTelefon ${COMPANY.phone}, ${COMPANY.email}`;

const customerFacts = (b: Booking): [string, string][] => [
  ["Termin", b.offerTitle],
  ["Wann", whenText(b)],
  [b.place === "telefon" ? "Wie" : "Wo", whereText(b)],
  ["Ansprechpartner", b.staffName],
];

/** Für den Kalender des Kunden: Text laut RFC 5545 schützen und nach 75 Bytes umbrechen */
export function ics(b: Booking, cancelUrl: string) {
  const time = (d: Date) => d.toISOString().replace(/[-:]|\.\d+/g, "");
  const text = (s: string) => s.replace(/[\\;,]/g, "\\$&").replace(/\r?\n/g, "\\n");
  const fold = (line: string) => {
    const out: string[] = [];
    let part = "";
    for (const ch of line) {
      if (Buffer.byteLength(part + ch) > 74) {
        out.push(part);
        part = " ";
      }
      part += ch;
    }
    return [...out, part].join("\r\n");
  };
  return ["BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Jokesch//Terminbuchung//DE", "METHOD:PUBLISH", "BEGIN:VEVENT",
    `UID:${b.id}@jokesch.de`, `DTSTAMP:${time(new Date())}`, `DTSTART:${time(b.startsAt)}`, `DTEND:${time(b.endsAt)}`,
    `SUMMARY:${text(`Jokesch: ${b.offerTitle}`)}`, `LOCATION:${text(b.place === "telefon" ? "Telefon" : whereText(b))}`,
    `DESCRIPTION:${text(`Ansprechpartner: ${b.staffName}\nTermin absagen: ${cancelUrl}`)}`, "END:VEVENT", "END:VCALENDAR", ""].map(fold).join("\r\n");
}

export function confirmationMail(b: Booking, cancelUrl: string): Mail {
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Ihr Termin am ${whenText(b)}`,
    ...body({
      title: "Ihr Termin ist gebucht",
      intro: `Guten Tag ${b.name}, vielen Dank für Ihre Buchung. Wir freuen uns auf das Gespräch mit Ihnen.`,
      facts: customerFacts(b),
      button: { text: "Termin ansehen oder absagen", url: cancelUrl },
      outro: `Passt es doch nicht? Dann sagen Sie bitte kurz über den Knopf ab, damit die Zeit wieder frei wird.\n\n${signature}`,
    }),
    attachments: [{ filename: "Termin.ics", content: Buffer.from(ics(b, cancelUrl)), contentType: "text/calendar; charset=utf-8" }],
  };
}

export function cancelledMail(b: Booking, by: "kunde" | "firma"): Mail {
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Abgesagt: Ihr Termin am ${whenText(b)}`,
    ...body({
      title: "Ihr Termin ist abgesagt",
      intro: by === "kunde" ? `Guten Tag ${b.name}, wir haben Ihre Absage erhalten.`
        : `Guten Tag ${b.name}, leider müssen wir diesen Termin absagen. Bitte entschuldigen Sie die Umstände.`,
      facts: customerFacts(b).slice(0, 2),
      outro: `${by === "kunde" ? "Einen neuen Termin können Sie jederzeit auf unserer Website buchen." : `Für einen neuen Termin rufen Sie uns gern an: ${COMPANY.phone}`}\n\n${signature}`,
    }),
  };
}

/** Für den Mitarbeiter und das Büro */
export function staffMail(b: Booking, to: string, what: "gebucht" | "abgesagt"): Mail {
  return {
    to, fromName: "Jokesch Website", replyTo: b.email,
    subject: `${what === "gebucht" ? "Neuer Termin" : "Termin vom Kunden abgesagt"}: ${b.name}, ${whenText(b)}`,
    ...body({
      title: what === "gebucht" ? "Neuer Termin über die Website" : "Der Kunde hat den Termin abgesagt",
      intro: what === "gebucht" ? "Der Termin steht schon im Firmenkalender." : "Der Termin ist aus dem Firmenkalender entfernt, die Zeit ist wieder frei.",
      facts: [["Angebot", `${b.offerTitle} (${placeText[b.place]})`], ["Wann", whenText(b)], ["Mitarbeiter", b.staffName], ["Kunde", b.name],
        ["Telefon", b.phone], ["E-Mail", b.email], ...(b.address ? [["Adresse", b.address] as [string, string]] : []),
        ...(b.message ? [["Nachricht", b.message] as [string, string]] : [])],
    }),
  };
}
