import { createHash } from "node:crypto";
import { Readable } from "node:stream";
import { buffer } from "node:stream/consumers";
import { managesMembers, type AppUser } from "./auth.js";
import { tx, type Db } from "./db.js";
import { ARCHIVED, visibleWhere } from "./routes/projects.js";
import { DATA_FOLDER, safeName, type Storage } from "./storage.js";
import { isPdf } from "./terms.js";

/** Unterordner im Projekt bzw. unter „Daten“ */
export const NOTES_FOLDER = "Lieferscheine";
export const MAX_PDF_BYTES = 40 * 1024 * 1024;

export class DeliveryNoteError extends Error {
  constructor(message: string, readonly status = 400) {
    super(message);
  }
}

export interface SentMail {
  to: string;
  at: string;
  terms: boolean;
}

export interface NoteRow {
  id: string;
  number: string | null;
  customerName: string;
  status: "entwurf" | "fertig";
  projectId: string | null;
  filePath: string | null;
  signedBy: string | null;
  finishedAt: string | null;
  mails: SentMail[];
  createdBy: string | null;
  createdByName: string | null;
  updatedAt: string;
}

const columns = `n.id, n.number, n.customer_name AS "customerName", n.status, n.project_id AS "projectId", n.file_path AS "filePath",
  n.signed_by AS "signedBy", n.finished_at AS "finishedAt", n.mails, n.created_by AS "createdBy",
  (SELECT u.display_name FROM users u WHERE u.id = n.created_by) AS "createdByName", n.updated_at AS "updatedAt"`;

const NOT_FOUND = "Lieferschein nicht gefunden";
const LOCKED = "Der Lieferschein ist schon abgeschlossen und lässt sich nicht mehr ändern.";

/** Fertige Lieferscheine aller sieht, wer Projekte und Mitglieder verwaltet; sonst nur die eigenen */
const seesAll = managesMembers;

/** Eigene Entwürfe und die letzten fertigen Lieferscheine, neueste zuerst (ohne Inhalt) */
export async function listNotes(db: Db, user: AppUser): Promise<NoteRow[]> {
  const r = await db.query(
    `(SELECT ${columns} FROM delivery_notes n WHERE n.created_by = $1 AND n.status = 'entwurf' ORDER BY n.updated_at DESC LIMIT 100)
     UNION ALL
     (SELECT ${columns} FROM delivery_notes n WHERE (n.created_by = $1 OR $2) AND n.status = 'fertig' ORDER BY n.finished_at DESC LIMIT 100)`,
    [user.id, seesAll(user)],
  );
  return r.rows;
}

export async function loadNote(db: Db, user: AppUser, id: string): Promise<NoteRow & { data: unknown }> {
  const r = await db.query(
    `SELECT ${columns}, n.data FROM delivery_notes n
     WHERE n.id = $1 AND (n.created_by = $2 OR ($3 AND n.status = 'fertig'))`,
    [id, user.id, seesAll(user)],
  );
  if (!r.rows[0]) throw new DeliveryNoteError(NOT_FOUND, 404);
  return r.rows[0];
}

/** Entwurf anlegen oder den eigenen Entwurf überschreiben. Es gilt der zuletzt gespeicherte Stand. */
export async function saveDraft(db: Db, user: AppUser, id: string, b: { customerName: string; data: unknown }): Promise<NoteRow> {
  const r = await db.query(
    `INSERT INTO delivery_notes (id, customer_name, data, created_by) VALUES ($1, $2, $3, $4)
     ON CONFLICT (id) DO UPDATE SET customer_name = EXCLUDED.customer_name, data = EXCLUDED.data, updated_at = now()
       WHERE delivery_notes.created_by = EXCLUDED.created_by AND delivery_notes.status = 'entwurf'
     RETURNING id`,
    [id, b.customerName, JSON.stringify(b.data), user.id],
  );
  const note = await loadNote(db, user, id);
  if (!r.rowCount) throw new DeliveryNoteError(LOCKED, 409);
  return note;
}

export async function deleteDraft(db: Db, user: AppUser, id: string) {
  const r = await db.query("DELETE FROM delivery_notes WHERE id = $1 AND created_by = $2 AND status = 'entwurf'", [id, user.id]);
  if (r.rowCount) return;
  await loadNote(db, user, id);
  throw new DeliveryNoteError(LOCKED, 409);
}

const berlinYear = () => Number(new Intl.DateTimeFormat("en", { timeZone: "Europe/Berlin", year: "numeric" }).format(new Date()));

/** Vergibt die Nummer beim ersten Aufruf; danach bleibt sie. */
export async function assignNumber(db: Db, user: AppUser, id: string): Promise<string> {
  return tx(db, async (c) => {
    const row = (await c.query("SELECT number FROM delivery_notes WHERE id = $1 AND created_by = $2 FOR UPDATE", [id, user.id])).rows[0];
    if (!row) throw new DeliveryNoteError(NOT_FOUND, 404);
    if (row.number) return row.number as string;
    const year = berlinYear();
    const next = await c.query(
      `INSERT INTO delivery_note_numbers (year, last) VALUES ($1, 1)
       ON CONFLICT (year) DO UPDATE SET last = delivery_note_numbers.last + 1 RETURNING last`, [year]);
    const number = `LS-${year}-${String(next.rows[0].last).padStart(4, "0")}`;
    await c.query("UPDATE delivery_notes SET number = $2 WHERE id = $1", [id, number]);
    return number;
  });
}

/** Ordner für das PDF: Projektordner oder „Daten“ */
async function folderOf(db: Pick<Db, "query">, projectId: string | null): Promise<string> {
  if (!projectId) return DATA_FOLDER;
  const folder = (await db.query("SELECT folder FROM projects WHERE id = $1", [projectId])).rows[0]?.folder as string | undefined;
  if (!folder) throw new DeliveryNoteError("Das Projekt hat keinen Ordner auf dem Server.", 409);
  return folder;
}

/**
 * PDF ablegen und den Lieferschein sperren. Kommt die Anfrage noch einmal (Antwort ging unterwegs verloren),
 * bleibt das zuerst gespeicherte PDF.
 */
export async function finishNote(db: Db, storage: Storage, user: AppUser, id: string,
  b: { pdf: Buffer; signedBy: string | null; projectId: string | null }): Promise<NoteRow> {
  if (!isPdf(b.pdf)) throw new DeliveryNoteError("Das ist keine PDF-Datei.");
  await tx(db, async (c) => {
    const row = (await c.query(
      `SELECT number, status, customer_name FROM delivery_notes WHERE id = $1 AND created_by = $2 FOR UPDATE`, [id, user.id])).rows[0];
    if (!row) throw new DeliveryNoteError(NOT_FOUND, 404);
    if (row.status === "fertig") return;
    if (!row.number) throw new DeliveryNoteError("Der Lieferschein hat noch keine Nummer.", 409);
    if (b.projectId) {
      const p = (await c.query(`SELECT p.status FROM projects p WHERE p.id = $1 AND ${visibleWhere(user, "$2")}`, [b.projectId, user.id])).rows[0];
      if (!p) throw new DeliveryNoteError("Projekt nicht gefunden", 404);
      if (p.status === ARCHIVED) throw new DeliveryNoteError("Das Projekt ist archiviert. Bitte einen anderen Ablageort wählen.", 409);
    }
    const name = `${NOTES_FOLDER}/${safeName(`${row.number} ${row.customer_name}`).slice(0, 100).trim()}.pdf`;
    const file = await storage.save(await folderOf(c, b.projectId), name, Readable.from([b.pdf]), MAX_PDF_BYTES);
    await c.query(
      `UPDATE delivery_notes SET status = 'fertig', project_id = $2, file_path = $3, signed_by = $4, file_sha256 = $5, finished_at = now(), updated_at = now()
       WHERE id = $1`, [id, b.projectId, file.path, b.signedBy, checksum(b.pdf)]);
  });
  return loadNote(db, user, id);
}

const checksum = (pdf: Buffer) => createHash("sha256").update(pdf).digest("hex");

/** Gespeichertes PDF eines fertigen Lieferscheins */
export async function openPdf(db: Db, storage: Storage, note: NoteRow) {
  if (!note.filePath) throw new DeliveryNoteError("Der Lieferschein ist noch nicht abgeschlossen.", 409);
  const file = await storage.open(await folderOf(db, note.projectId), note.filePath);
  const expected = (await db.query("SELECT file_sha256 FROM delivery_notes WHERE id = $1", [note.id])).rows[0]?.file_sha256 as string | null;
  if (!expected) return file;
  // Der Ordner ist auch ein Netzlaufwerk: Gezeigt und verschickt wird nur, was unterschrieben wurde
  const pdf = file.size > MAX_PDF_BYTES ? null : await buffer(file.stream);
  file.stream.destroy();
  if (!pdf || checksum(pdf) !== expected) {
    throw new DeliveryNoteError("Die PDF-Datei wurde nach dem Abschließen verändert. Bitte im Ordner die ursprüngliche Fassung wiederherstellen.", 409);
  }
  return { ...file, size: pdf.length, stream: Readable.from([pdf]) };
}

export async function addMails(db: Db, id: string, mails: SentMail[]) {
  await db.query("UPDATE delivery_notes SET mails = mails || $2::jsonb WHERE id = $1", [id, JSON.stringify(mails)]);
}
