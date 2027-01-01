import { BRAND, LOGO } from "./brand.js";
import { type Booking, type Customer, placeText, type Wish, whenText, whereText } from "./booking.js";
import { COMPANY, OFFICE_EMAIL } from "./company.js";
import { esc } from "./html.js";
import type { Mail } from "./mail.js";

const FROM = "Jokesch";
const LOGO_CID = "logo@jokesch.de";

const signature = `${COMPANY.name}, ${COMPANY.street}, ${COMPANY.city}\nTelefon ${COMPANY.phone}, ${COMPANY.email}`;

type Files = NonNullable<Mail["attachments"]>;
const withFiles = (files: Files, mail: Mail): Mail => ({ ...mail, attachments: [...(mail.attachments ?? []), ...files] });

interface Content {
  title: string;
  intro: string;
  facts: [string, string][];
  button?: { text: string; url: string };
  outro?: string;
}

function body(c: Content) {
  const text = [c.title, "", c.intro, "", ...c.facts.map(([k, v]) => `${k}: ${v}`),
    ...(c.button ? ["", `${c.button.text}: ${c.button.url}`] : []), ...(c.outro ? ["", c.outro] : []), "", signature].join("\n");
  const font = "font-family:Poppins,'Helvetica Neue',Arial,sans-serif";
  // Tabellen und bgcolor, weil Outlook nur das kennt. Das Logo hat einen eigenen schwarzen Grund: Manche Programme hellen E-Mails auf.
  const html = `<!doctype html><html lang="de"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="color-scheme" content="dark"><meta name="supported-color-schemes" content="dark"><title>${esc(c.title)}</title></head>
<body bgcolor="${BRAND.black}" style="margin:0;padding:0;background:${BRAND.black};${font};color:${BRAND.text}">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" bgcolor="${BRAND.black}"><tr><td align="center" style="padding:36px 20px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:560px;text-align:left;${font}">
<tr><td style="padding-bottom:40px"><img src="cid:${LOGO_CID}" width="${LOGO.width}" height="${LOGO.height}" alt="media@home Jokesch" style="display:block;border:0;color:${BRAND.text};font-size:20px;font-weight:bold"></td></tr>
<tr><td style="padding-bottom:18px;font-size:36px;line-height:1.05;font-weight:800;letter-spacing:-1.6px;color:${BRAND.text}">${esc(c.title)}<span style="color:${BRAND.blue}">.</span></td></tr>
<tr><td style="padding-bottom:28px;font-size:16px;line-height:1.6;color:${BRAND.muted}">${esc(c.intro)}</td></tr>
<tr><td bgcolor="${BRAND.card}" style="background:${BRAND.card};border:1px solid ${BRAND.line};border-radius:20px;padding:10px 24px">
<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="${font}">
${c.facts.map(([k, v], i) => `<tr><td style="padding:14px 0;${i ? `border-top:1px solid ${BRAND.line};` : ""}font-size:16px;line-height:1.5;color:${BRAND.text}"><span style="font-size:13px;color:${BRAND.muted}">${esc(k)}</span><br><b style="font-weight:600">${esc(v).replace(/\n/g, "<br>")}</b></td></tr>`).join("\n")}
</table></td></tr>
${c.button ? `<tr><td style="padding-top:28px"><table role="presentation" cellpadding="0" cellspacing="0"><tr><td bgcolor="${BRAND.blue}" style="background:${BRAND.blue};border-radius:999px"><a href="${esc(c.button.url)}" style="display:inline-block;padding:15px 28px;font-size:16px;font-weight:600;color:#ffffff;text-decoration:none;${font}">${esc(c.button.text)} &rarr;</a></td></tr></table></td></tr>` : ""}
${c.outro ? `<tr><td style="padding-top:28px;font-size:15px;line-height:1.6;color:${BRAND.muted}">${esc(c.outro)}</td></tr>` : ""}
<tr><td style="padding-top:36px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="${font}"><tr><td style="padding-top:20px;border-top:1px solid ${BRAND.line};font-size:13px;line-height:1.7;color:${BRAND.muted}">
${esc(COMPANY.name)}, ${esc(COMPANY.street)}, ${esc(COMPANY.city)}<br>
<a href="tel:${COMPANY.phone.replace(/\s/g, "")}" style="color:${BRAND.text};text-decoration:none">${esc(COMPANY.phone)}</a> &nbsp;·&nbsp; <a href="mailto:${COMPANY.email}" style="color:${BRAND.text};text-decoration:none">${esc(COMPANY.email)}</a> &nbsp;·&nbsp; <a href="https://${COMPANY.website}" style="color:${BRAND.text};text-decoration:none">${esc(COMPANY.website)}</a></td></tr></table></td></tr>
</table></td></tr></table></body></html>`;
  return { text, html, attachments: [{ filename: "jokesch.png", content: LOGO.png, contentType: "image/png", cid: LOGO_CID }] };
}

/**
 * E-Mails an Kunden gehen an eine Adresse, die niemand geprüft hat. Name und Anschrift aus dem Formular stehen deshalb
 * nicht darin, sonst ließe sich über unser Postfach fremder Text verschicken. Die Anschrift zeigt die Seite hinter dem Knopf.
 */
const mailWhere = (b: Pick<Booking, "place" | "address" | "phone">) =>
  `${placeText[b.place]}\n${b.place === "vorort" ? "An der Adresse, die Sie angegeben haben" : whereText(b)}`;

const mailFacts = (b: Booking): [string, string][] => [
  ["Termin", b.offerTitle],
  ["Wann", whenText(b)],
  ["Wo", mailWhere(b)],
  ["Ihr Fachplaner", b.staffName],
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
    `SUMMARY:${text(`Jokesch: ${b.offerTitle}`)}`, `LOCATION:${text(b.place === "telefon" ? "Telefon" : b.place === "video" ? "Videokonferenz" : b.place === "vorort" ? placeText.vorort : whereText(b))}`,
    `DESCRIPTION:${text(`Ihr Fachplaner: ${b.staffName}\nTermin absagen: ${cancelUrl}`)}`, "END:VEVENT", "END:VCALENDAR", ""].map(fold).join("\r\n");
}

/** Antworten, Nachricht und Dateien für uns */
const customerNotes = (c: Customer): [string, string][] => [
  ...c.answers.map((a): [string, string] => [a.frage, a.antwort]),
  ...(c.message ? [["Nachricht", c.message] as [string, string]] : []),
  ...(c.filesFolder ? [["Fotos und Pläne", `Daten/${c.filesFolder}`] as [string, string]] : []),
];

/** `notes`: Hinweise zu Anfahrt und Vorbereitung */
export function confirmationMail(b: Booking, cancelUrl: string, notes: [string, string][] = []): Mail {
  const mail = body({
    title: "Ihr Termin ist gebucht",
    intro: `Guten Tag, vielen Dank für Ihre Buchung. Wir freuen uns auf das Gespräch mit Ihnen.`,
    facts: [...mailFacts(b), ...notes],
    button: { text: "Termin ansehen oder absagen", url: cancelUrl },
    outro: `Passt es doch nicht? Dann sagen Sie bitte kurz über den Knopf ab, damit die Zeit wieder frei wird.`,
  });
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Ihr Termin am ${whenText(b)}`, ...mail,
    attachments: [{ filename: "Termin.ics", content: Buffer.from(ics(b, cancelUrl)), contentType: "text/calendar; charset=utf-8" }, ...mail.attachments],
  };
}

/** Am Tag vorher */
export function reminderMail(b: Booking, cancelUrl: string, notes: [string, string][] = []): Mail {
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Erinnerung: Ihr Termin am ${whenText(b)}`,
    ...body({
      title: "Ihr Termin steht an",
      intro: `Guten Tag, eine kurze Erinnerung an Ihren Termin. Wir freuen uns auf Sie.`,
      facts: [...mailFacts(b), ...notes],
      button: { text: "Termin ansehen oder absagen", url: cancelUrl },
      outro: `Passt es doch nicht? Dann sagen Sie bitte kurz über den Knopf ab oder rufen Sie uns an: ${COMPANY.phone}`,
    }),
  };
}

/** Am Tag danach, nur mit Einwilligung */
export function reviewMail(b: Booking, url: string): Mail {
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: "Wie war Ihr Termin bei Jokesch?",
    ...body({
      title: "Vielen Dank für das Gespräch",
      intro: `Guten Tag, wie zufrieden waren Sie mit Ihrem Termin? Über eine kurze, ehrliche Bewertung freuen wir uns.`,
      facts: mailFacts(b).slice(0, 2),
      button: { text: "Bewertung schreiben", url },
      outro: "Sie bekommen diese E-Mail einmalig, weil Sie bei der Buchung zugestimmt haben. Eine weitere Nachricht dazu schicken wir nicht.",
    }),
  };
}

export function cancelledMail(b: Booking, by: "kunde" | "firma"): Mail {
  return {
    to: b.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Abgesagt: Ihr Termin am ${whenText(b)}`,
    ...body({
      title: "Ihr Termin ist abgesagt",
      intro: by === "kunde" ? `Guten Tag, wir haben Ihre Absage erhalten.`
        : `Guten Tag, leider müssen wir diesen Termin absagen. Bitte entschuldigen Sie die Umstände.`,
      facts: mailFacts(b).slice(0, 2),
      outro: `${by === "kunde" ? "Einen neuen Termin können Sie jederzeit auf unserer Website buchen." : `Für einen neuen Termin rufen Sie uns gern an: ${COMPANY.phone}`}`,
    }),
  };
}

const wishFacts = (w: Wish): [string, string][] => [
  ["Termin", w.offerTitle],
  ["Ihr Wunsch", whenText(w)],
  ["Wo", mailWhere(w)],
];

export function requestedMail(w: Wish): Mail {
  return {
    to: w.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Ihre Anfrage für ${whenText(w)}`,
    ...body({
      title: "Ihre Anfrage ist da",
      intro: `Guten Tag, vielen Dank für Ihre Anfrage. Der Termin steht noch nicht fest. Wir prüfen ihn und melden uns per E-Mail.`,
      facts: wishFacts(w),
    }),
  };
}

export function declinedMail(w: Wish, message: string): Mail {
  return {
    to: w.email, fromName: FROM, replyTo: OFFICE_EMAIL, subject: `Ihre Anfrage für ${whenText(w)}`,
    ...body({
      title: "Zu dieser Zeit klappt es leider nicht",
      intro: message || `Guten Tag, leider können wir Ihren Wunschtermin nicht möglich machen.`,
      facts: wishFacts(w).slice(0, 2),
      outro: `Freie Zeiten am Tag finden Sie auf unserer Website. Oder rufen Sie uns an, dann finden wir gemeinsam einen Abend: ${COMPANY.phone}`,
    }),
  };
}

/** An alle, die zusagen könnten; `files` sind die Fotos und Pläne des Kunden */
export function wishMail(w: Wish, to: string, url: string, files: Files = []): Mail {
  return withFiles(files, {
    to, fromName: "Jokesch Website", replyTo: w.email, subject: `Anfrage für den Abend: ${w.name}, ${whenText(w)}`,
    ...body({
      title: "Anfrage für einen Abendtermin",
      intro: "Bitte zusagen oder ablehnen. Der Kunde bekommt die Antwort automatisch per E-Mail.",
      facts: [["Angebot", `${w.offerTitle} (${placeText[w.place]})`], ["Wunsch", whenText(w)], ["Kunde", w.name], ["Telefon", w.phone], ["E-Mail", w.email],
        ...(w.address ? [["Adresse", w.address] as [string, string]] : []), ...customerNotes(w)],
      button: { text: "Anfrage beantworten", url },
    }),
  });
}

/** Für den Mitarbeiter und das Büro */
export function staffMail(b: Booking, to: string, what: "gebucht" | "abgesagt", files: Files = []): Mail {
  return withFiles(files, {
    to, fromName: "Jokesch Website", replyTo: b.email,
    subject: `${what === "gebucht" ? "Neuer Termin" : "Termin vom Kunden abgesagt"}: ${b.name}, ${whenText(b)}`,
    ...body({
      title: what === "gebucht" ? "Neuer Termin über die Website" : "Der Kunde hat den Termin abgesagt",
      intro: what === "gebucht" ? `Der Termin steht schon im Firmenkalender.${b.place === "video" ? " Bitte schick dem Kunden vorher den Link zur Videokonferenz, er wartet darauf." : ""}` : "Der Termin ist aus dem Firmenkalender entfernt, die Zeit ist wieder frei.",
      facts: [["Angebot", `${b.offerTitle} (${placeText[b.place]})`], ["Wann", whenText(b)], ["Mitarbeiter", b.staffName], ["Kunde", b.name],
        ["Telefon", b.phone], ["E-Mail", b.email], ...(b.address ? [["Adresse", b.address] as [string, string]] : []),
        ...customerNotes(b)],
    }),
  });
}
