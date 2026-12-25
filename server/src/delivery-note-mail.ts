import { COMPANY, OFFICE_EMAIL } from "./company.js";
import type { NoteRow } from "./delivery-notes.js";
import { esc } from "./html.js";
import type { Mail } from "./mail.js";

const PDF = "application/pdf";

/** E-Mail mit dem Lieferschein. `terms`: AGB als zweiter Anhang; der Link darauf steht für Kunden immer im Text. */
export function deliveryNoteMail(note: NoteRow, pdf: Buffer, terms: Buffer | null, forOffice: boolean): Omit<Mail, "to"> {
  const day = new Date(note.finishedAt!).toLocaleDateString("de-DE", { timeZone: "Europe/Berlin", day: "2-digit", month: "2-digit", year: "numeric" });
  const lines = forOffice
    ? [
      `Lieferschein ${note.number} für ${note.customerName}, erstellt von ${note.createdByName ?? "unbekannt"}.`,
      note.signedBy ? `Unterschrieben von ${note.signedBy} am ${day}.` : `Ohne Unterschrift, der Kunde war am ${day} nicht da.`,
    ]
    : [
      "Guten Tag,",
      `anbei erhalten Sie unseren Lieferschein ${note.number} vom ${day}${terms ? " und unsere Allgemeinen Geschäftsbedingungen" : ""} als PDF.`,
      "Bei Fragen antworten Sie einfach auf diese E-Mail oder rufen Sie uns an.",
    ];
  const signature = [COMPANY.name, COMPANY.street, COMPANY.city, `Telefon ${COMPANY.phone}`, COMPANY.email];
  const legal = [`Geschäftsführer: ${COMPANY.manager}`, ...(COMPANY.register ? [COMPANY.register] : []), `USt-IdNr. ${COMPANY.vatId}`].join(" · ");
  return {
    subject: forOffice ? `Lieferschein ${note.number}: ${note.customerName}` : `Lieferschein ${note.number} der ${COMPANY.name}`,
    fromName: COMPANY.name,
    replyTo: OFFICE_EMAIL,
    text: [
      lines.join("\n\n"),
      ...(forOffice ? [] : [`Mit freundlichen Grüßen\n${signature.join("\n")}`, `AGB: ${COMPANY.termsUrl}`, legal]),
    ].join("\n\n"),
    html: `<!doctype html><html lang="de"><body style="margin:0;padding:24px;font-family:Arial,sans-serif;font-size:15px;line-height:1.5;color:#0a0a0b">
${lines.map((l) => `<p>${esc(l)}</p>`).join("\n")}
${forOffice ? "" : `<p>Mit freundlichen Grüßen<br>${signature.map(esc).join("<br>")}</p>
<p style="font-size:13px;color:#575d66"><a href="${esc(COMPANY.termsUrl)}" style="color:#1c74b3">Allgemeine Geschäftsbedingungen</a><br>${esc(legal)}</p>`}
</body></html>`,
    attachments: [
      { filename: `Lieferschein ${note.number}.pdf`, content: pdf, contentType: PDF },
      ...(terms ? [{ filename: `AGB ${COMPANY.name}.pdf`, content: terms, contentType: PDF }] : []),
    ],
  };
}
