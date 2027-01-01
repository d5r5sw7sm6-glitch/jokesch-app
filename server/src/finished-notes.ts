import type { Db } from "./db.js";
import { DATA_FOLDER } from "./storage.js";

/** Liegt an diesem Pfad (oder in diesem Ordner) ein abgeschlossener Lieferschein? `path` ohne Unterschied zwischen groß und klein */
export async function holdsFinishedNote(db: Db, folder: string, path: string): Promise<boolean> {
  const key = (p: string) => p.normalize("NFC").toLowerCase();
  const r = await db.query<{ filePath: string }>(
    `SELECT n.file_path AS "filePath" FROM delivery_notes n LEFT JOIN projects p ON p.id = n.project_id
     WHERE n.status = 'fertig' AND CASE WHEN n.project_id IS NULL THEN $2 ELSE p.folder END = $1`, [folder, DATA_FOLDER]);
  const wanted = key(path);
  return r.rows.some((n) => key(n.filePath) === wanted || key(n.filePath).startsWith(`${wanted}/`));
}
