import type { FastifyInstance } from "fastify";
import type { Readable } from "node:stream";
import { buffer } from "node:stream/consumers";
import { z } from "zod";
import { COMPANY, OFFICE_EMAIL } from "../company.js";
import type { Db } from "../db.js";
import { deliveryNoteMail } from "../delivery-note-mail.js";
import {
  addMails, assignNumber, deleteDraft, DeliveryNoteError, finishNote, listNotes, loadNote, MAX_PDF_BYTES, openPdf, saveDraft, type SentMail,
} from "../delivery-notes.js";
import { orderDeliveries, suggestions } from "../delivery-note-suggestions.js";
import type { HiwArticleCache } from "../hiw.js";
import type { Mailer } from "../mail.js";
import { disposition, type Storage } from "../storage.js";
import type { TermsProvider } from "../terms.js";
import { onlyRawBody } from "../upload.js";

type ById = { Params: { id: string } };

/** Entwürfe enthalten die Skizzen und werden deshalb größer als andere Anfragen */
const DRAFT_LIMIT = 15 * 1024 * 1024;

const draftBody = z.object({
  customerName: z.string().trim().min(1, "Bitte einen Kunden eintragen").max(200),
  data: z.record(z.string(), z.unknown()),
});
const finishQuery = z.object({
  /** Name neben der Unterschrift; fehlt = Kunde war nicht da */
  signedBy: z.string().trim().max(200).optional().transform((s) => s || null),
  /** Projekt, in dessen Ordner das PDF kommt; fehlt = „Daten“ */
  projectId: z.string().uuid().optional().transform((s) => s ?? null),
});
const sendBody = z.object({
  customerEmail: z.string().trim().email("Die E-Mail-Adresse des Kunden ist nicht gültig.").nullish(),
  office: z.boolean().default(false),
  withTerms: z.boolean().default(false),
}).refine((b) => b.customerEmail || b.office, "Bitte einen Empfänger auswählen");

/** „71240,70855“: Auftragsnummern aus HIW, höchstens 50 */
const ordersQuery = z.object({ nr: z.string().regex(/^\d{1,9}(,\d{1,9}){0,49}$/, "Ungültige Auftragsnummern") });

/** Lieferscheine vom iPad: Entwürfe sichern, abschließen (PDF ablegen und sperren), verschicken. */
export function deliveryNoteRoutes(app: FastifyInstance, db: Db, opts: {
  storage: Storage; mailer: Mailer | null; terms: TermsProvider; articles: HiwArticleCache;
}) {
  /** Firmenangaben für das PDF und ob der Versand eingerichtet ist */
  app.get("/delivery-notes/info", async () => ({ company: COMPANY, officeEmail: OFFICE_EMAIL, mailReady: opts.mailer !== null }));

  /** Häufig und zuletzt benutzte Produkte und Arbeiten zum Antippen */
  app.get("/delivery-notes/suggestions", async (req) => suggestions(db, req.user, await opts.articles.list()));

  /** Was von diesen HIW-Aufträgen schon auf Lieferscheinen steht: ?nr=71240,70855 */
  app.get("/delivery-notes/orders", async (req) => orderDeliveries(db, req.user, ordersQuery.parse(req.query).nr.split(",").map(Number)));

  app.get("/delivery-notes", async (req) => listNotes(db, req.user));
  app.get<ById>("/delivery-notes/:id", async (req) => loadNote(db, req.user, req.params.id));

  app.put<ById>("/delivery-notes/:id", { bodyLimit: DRAFT_LIMIT }, async (req) =>
    saveDraft(db, req.user, req.params.id, draftBody.parse(req.body)));

  app.delete<ById>("/delivery-notes/:id", async (req) => {
    await deleteDraft(db, req.user, req.params.id);
    return { ok: true };
  });

  app.post<ById>("/delivery-notes/:id/number", async (req) => ({ number: await assignNumber(db, req.user, req.params.id) }));

  /** Fertiges PDF als application/octet-stream: ?signedBy=Name&projectId=… */
  app.put<ById>("/delivery-notes/:id/pdf", { bodyLimit: MAX_PDF_BYTES, onRequest: onlyRawBody }, async (req) => {
    const q = finishQuery.parse(req.query);
    if (Number(req.headers["content-length"] ?? 0) > MAX_PDF_BYTES) throw new DeliveryNoteError("Das PDF ist zu groß.", 413);
    return finishNote(db, opts.storage, req.user, req.params.id, { ...q, pdf: await readLimited(req.body as Readable) });
  });

  app.get<ById>("/delivery-notes/:id/pdf", async (req, reply) => {
    const f = await openPdf(db, opts.storage, await loadNote(db, req.user, req.params.id));
    return reply
      .header("content-type", f.type)
      .header("content-length", f.size)
      .header("content-disposition", disposition(f.name, true))
      .send(f.stream);
  });

  /** An Kunde und/oder Büro. Fehlgeschlagene Adressen stehen in `failed`, die anderen sind verschickt. */
  app.post<ById>("/delivery-notes/:id/send", async (req) => {
    const b = sendBody.parse(req.body);
    if (!opts.mailer) throw new DeliveryNoteError("Das Postfach für E-Mails ist auf dem Server noch nicht eingerichtet.", 409);
    const note = await loadNote(db, req.user, req.params.id);
    const pdf = await buffer((await openPdf(db, opts.storage, note)).stream);
    const terms = b.customerEmail && b.withTerms ? await opts.terms() : null;
    const sent: SentMail[] = [];
    const failed: { to: string; error: string }[] = [];
    const targets = [
      ...(b.customerEmail ? [{ to: b.customerEmail, forOffice: false }] : []),
      ...(b.office ? [{ to: OFFICE_EMAIL, forOffice: true }] : []),
    ];
    for (const { to, forOffice } of targets) {
      const attached = forOffice ? null : terms;
      try {
        await opts.mailer.send({ to, ...deliveryNoteMail(note, pdf, attached, forOffice) });
        sent.push({ to, at: new Date().toISOString(), terms: attached !== null });
      } catch (e) {
        req.log.error(`Lieferschein ${note.number} nicht verschickt: ${(e as Error).message}`);
        failed.push({ to, error: (e as Error).message });
      }
    }
    if (sent.length) await addMails(db, note.id, sent);
    return { sent, failed, termsMissing: Boolean(b.customerEmail && b.withTerms && !terms) };
  });
}

async function readLimited(body: Readable | undefined): Promise<Buffer> {
  if (!body || typeof body.pipe !== "function") throw new DeliveryNoteError("Bitte als application/octet-stream senden", 415);
  const chunks: Buffer[] = [];
  let size = 0;
  for await (const chunk of body as AsyncIterable<Buffer>) {
    size += chunk.length;
    if (size > MAX_PDF_BYTES) throw new DeliveryNoteError("Das PDF ist zu groß.", 413);
    chunks.push(chunk);
  }
  return Buffer.concat(chunks);
}
