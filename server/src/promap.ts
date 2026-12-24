import { createHash, randomBytes } from "node:crypto";
import { createWriteStream } from "node:fs";
import { chmod, copyFile, lstat, mkdir, open, readdir, readFile, rename, rm, rmdir } from "node:fs/promises";
import path from "node:path";
import type { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { AppUser } from "./auth.js";
import type { Db } from "./db.js";
import { ARCHIVED, visibleWhere } from "./routes/projects.js";
import { contentType, PROMAP_FOLDER, searchKey, StorageError } from "./storage.js";

export const PROMAP_MAX_BYTES = 25 * 1024 * 1024;
/** Papierkorb und alte Fassungen: so lange aufheben (Entscheidung des Inhabers vom 24.12.2026) */
export const PROMAP_KEEP_DAYS = 30;
const TRASH = "_Papierkorb";
const OLD = "_Alte Fassungen";
const UPLOAD_PREFIX = ".upload-";
/** `now` liegt etwas zurück: Eine Änderung, die gerade noch gespeichert wird, fehlt sonst im nächsten Abgleich */
const OVERLAP_SECONDS = 5;

const UUID = "[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}";
const JOURNAL = new RegExp(`^${UUID}$`);
const FILE = new RegExp(
  `^(${UUID})/(?:mappe\\.json|seiten/(${UUID})/(?:seite\\.json|zeichnung\\.pkdrawing|vorschau\\.png|erkannt\\.txt|fotos/[A-Za-z0-9_-]{1,100}\\.(?:jpg|jpeg|png)))$`,
);

/** Erlaubt nur die Dateien einer ProMap-Bibliothek; UUIDs werden groß geschrieben wie in ProMap. */
export function promapPath(raw: string | undefined): { path: string; journal: string } {
  const m = FILE.exec(raw ?? "");
  if (!m) throw new StorageError("Ungültiger Pfad");
  const parts = m[0].split("/");
  parts[0] = parts[0]!.toUpperCase();
  if (m[2]) parts[2] = m[2].toUpperCase();
  return { path: parts.join("/"), journal: parts[0] };
}

export function promapJournal(raw: string): string {
  if (!JOURNAL.test(raw)) throw new StorageError("Ungültige Mappe");
  return raw.toUpperCase();
}

export interface ProMapFile {
  path: string;
  size: number;
  modified: string;
  sha256: string;
  deleted: boolean;
}

/** Mappe, wie die Jokesch-App sie in der Projektliste und in der Suche zeigt */
export interface ProMapSummary {
  id: string;
  title: string;
  customerName: string;
  address: string;
  hiwCustomerNo: number | null;
  /** Zugeordnetes Projekt; ohne eines steht die Mappe als eigener Eintrag in der Projektliste */
  projectId: string | null;
  /** Seiten mit Vorschaubild in der Reihenfolge der Mappe; `hit`: Der Suchtext steht auf dieser Seite */
  pages: { number: number; path: string; size: number; modifiedAt: string; hit: boolean }[];
}
export type SaveResult = { ok: true; file: ProMapFile } | { ok: false; sha256: string | null };

const day = (d: Date) => new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Berlin", dateStyle: "short" }).format(d);
const columns = "path, size::float8 AS size, modified, sha256, deleted";
/** Mehr Treffer liefert die Suche nicht auf einmal */
const SEARCH_LIMIT = 100;
const SEARCHABLE = /\/(mappe\.json|erkannt\.txt)$/;

const text = (v: unknown) => (typeof v === "string" ? v.trim() : typeof v === "number" ? String(v) : "");

/** Die Angaben aus mappe.json, die die Jokesch-App braucht. Den Inhalt schreibt ProMap, deshalb wird nichts vorausgesetzt. */
function describe(content: unknown) {
  const m = (content ?? {}) as Record<string, unknown>;
  const c = (m.contact && typeof m.contact === "object" ? m.contact : {}) as Record<string, unknown>;
  const place = [text(c.zip), text(c.city)].filter(Boolean).join(" ");
  const number = Number(text(m.hiwCustomerNo));
  return {
    title: text(m.title) || "Ohne Titel",
    customerName: text(c.name),
    address: [text(c.street), place].filter(Boolean).join(", "),
    hiwCustomerNo: Number.isInteger(number) && number > 0 ? number : null,
    pageIds: (Array.isArray(m.pageOrder) ? m.pageOrder : []).map((p) => text(p).toUpperCase()),
  };
}

/** Suchtext einer Datei; NULL-Zeichen kann Postgres nicht speichern */
function searchText(rel: string, raw: string): string {
  if (!rel.endsWith("/mappe.json")) return searchKey(raw).replaceAll("\0", " ");
  const m = describe(JSON.parse(raw));
  return searchKey([m.title, m.customerName, m.address, m.hiwCustomerNo ?? ""].join("\n")).replaceAll("\0", " ");
}

const isMissing = (e: unknown) => (e as NodeJS.ErrnoException).code === "ENOENT";

/** Ablage der ProMap-Mappen im Ordner „ProMap“ der Freigabe samt Verzeichnis in der Datenbank. */
export class ProMapStore {
  private readonly root: string;
  private readonly queues = new Map<string, Promise<unknown>>();

  constructor(private readonly db: Db, storageRoot: string) {
    this.root = path.resolve(storageRoot, PROMAP_FOLDER);
  }

  private abs(rel: string) {
    return path.join(this.root, rel);
  }

  /**
   * Legt den Ordner an und sperrt ihn für andere Benutzer: Über das Netzlaufwerk ließen sich Mappen sonst
   * am Recht `canEditProMap` vorbei ändern, und das Verzeichnis in der Datenbank würde nicht mehr stimmen.
   */
  async init() {
    await mkdir(this.root, { recursive: true, mode: 0o700 });
    await chmod(this.root, 0o700);
  }

  /** Änderungen an einer Mappe laufen nacheinander, verschiedene Mappen gleichzeitig. */
  private async exclusive<T>(journal: string, fn: () => Promise<T>): Promise<T> {
    const run = (this.queues.get(journal) ?? Promise.resolve()).then(fn);
    const settled = run.catch(() => {});
    this.queues.set(journal, settled);
    try {
      return await run;
    } finally {
      if (this.queues.get(journal) === settled) this.queues.delete(journal);
    }
  }

  private async isFile(rel: string) {
    return (await lstat(this.abs(rel)).catch(() => undefined))?.isFile() ?? false;
  }

  /** Alle mappe.json-Inhalte für die Übersicht. */
  async journals(): Promise<unknown[]> {
    const r = await this.db.query("SELECT content FROM promap_files WHERE content IS NOT NULL AND NOT deleted ORDER BY path");
    return r.rows.map((row) => row.content);
  }

  /** Geänderte und gelöschte Dateien seit `since`; ohne `since` alle vorhandenen. */
  async changes(since?: string): Promise<{ now: string; files: ProMapFile[] }> {
    const now = (await this.db.query("SELECT clock_timestamp() - make_interval(secs => $1) AS now", [OVERLAP_SECONDS])).rows[0].now;
    const r = since
      ? await this.db.query(`SELECT ${columns} FROM promap_files WHERE modified >= $1 ORDER BY modified, path`, [since])
      : await this.db.query(`SELECT ${columns} FROM promap_files WHERE NOT deleted ORDER BY modified, path`);
    return { now, files: r.rows };
  }

  async open(raw: string | undefined) {
    const { path: rel } = promapPath(raw);
    if (!(await this.isFile(rel))) throw new StorageError("Datei nicht gefunden", 404);
    // Größe und Inhalt aus derselben geöffneten Datei, auch wenn sie gerade ersetzt wird
    const handle = await open(this.abs(rel), "r").catch((e) => {
      throw isMissing(e) ? new StorageError("Datei nicht gefunden", 404) : e;
    });
    try {
      const { size } = await handle.stat();
      return { stream: handle.createReadStream(), size, name: path.posix.basename(rel), type: contentType(rel) };
    } catch (e) {
      await handle.close();
      throw e;
    }
  }

  /**
   * Speichert eine Datei. Mit `expected` (Prüfsumme der Fassung, von der die Änderung ausgeht) wird nichts
   * überschrieben, was inzwischen jemand anderes geändert hat.
   */
  async save(raw: string | undefined, data: Readable, expected?: string): Promise<SaveResult> {
    const { path: rel, journal } = promapPath(raw);
    await mkdir(this.root, { recursive: true, mode: 0o700 });
    const tmp = this.abs(UPLOAD_PREFIX + randomBytes(8).toString("hex"));
    const hash = createHash("sha256");
    let size = 0;
    try {
      await pipeline(
        data,
        async function* (source) {
          for await (const chunk of source as AsyncIterable<Buffer>) {
            size += chunk.length;
            if (size > PROMAP_MAX_BYTES) throw new StorageError("Datei ist zu groß", 413);
            hash.update(chunk);
            yield chunk;
          }
        },
        createWriteStream(tmp),
      );
      const sha256 = hash.digest("hex");
      const content = rel.endsWith("/mappe.json") ? await readJson(tmp) : null;
      const search = SEARCHABLE.test(rel) ? searchText(rel, content ?? (await readFile(tmp, "utf8"))) : null;
      return await this.exclusive(journal, async (): Promise<SaveResult> => {
        const row = (await this.db.query<ProMapFile>(`SELECT ${columns} FROM promap_files WHERE path = $1 AND NOT deleted`, [rel])).rows[0];
        // Schon gespeichert, z. B. weil beim ersten Versuch nur die Antwort verloren ging
        if (row?.sha256 === sha256 && (await this.isFile(rel))) return { ok: true, file: row };
        if (expected && expected !== row?.sha256) return { ok: false, sha256: row?.sha256 ?? null };
        await this.keepOld(rel);
        await mkdir(path.dirname(this.abs(rel)), { recursive: true });
        await rename(tmp, this.abs(rel));
        const r = await this.db.query<ProMapFile>(
          `INSERT INTO promap_files (path, size, sha256, content, search) VALUES ($1, $2, $3, $4, $5)
           ON CONFLICT (path) DO UPDATE SET size = $2, sha256 = $3, content = $4, search = $5, modified = clock_timestamp(), deleted = false
           RETURNING ${columns}`,
          [rel, size, sha256, content, search],
        );
        return { ok: true, file: r.rows[0]! };
      });
    } finally {
      await rm(tmp, { force: true });
    }
  }

  /**
   * ProMap speichert nach fast jedem Strich, deshalb höchstens eine alte Fassung je Datei und Tag: der Stand
   * vor der ersten Änderung. Vorschaubild und Suchtext erzeugt ProMap jederzeit neu.
   */
  private async keepOld(rel: string) {
    if (/\/(vorschau\.png|erkannt\.txt)$/.test(rel) || !(await this.isFile(rel))) return;
    const target = `${OLD}/${day(new Date())}/${rel}`;
    if (await this.isFile(target)) return;
    await mkdir(path.dirname(this.abs(target)), { recursive: true });
    // Kopieren statt verschieben: Die Datei fehlt so nie, auch wenn der Server mittendrin stehen bleibt
    const tmp = this.abs(UPLOAD_PREFIX + randomBytes(8).toString("hex"));
    try {
      await copyFile(this.abs(rel), tmp);
      await rename(tmp, this.abs(target));
    } finally {
      await rm(tmp, { force: true });
    }
  }

  /** Verschiebt eine Datei oder Mappe in den Papierkorb; fehlt sie schon, ist nichts zu tun. */
  private async trash(rel: string) {
    const ext = path.posix.extname(rel);
    const base = `${TRASH}/${day(new Date())}/${rel.slice(0, rel.length - ext.length)}`;
    let target = base + ext;
    for (let n = 2; await lstat(this.abs(target)).catch(() => undefined); n++) target = `${base} (${n})${ext}`;
    if (!(await lstat(this.abs(rel)).catch(() => undefined))) return;
    await mkdir(path.dirname(this.abs(target)), { recursive: true });
    await rename(this.abs(rel), this.abs(target));
  }

  async removeFile(raw: string | undefined) {
    const { path: rel, journal } = promapPath(raw);
    await this.exclusive(journal, async () => {
      await this.trash(rel);
      await this.db.query(
        "UPDATE promap_files SET deleted = true, content = NULL, search = NULL, modified = clock_timestamp() WHERE path = $1 AND NOT deleted", [rel]);
      // Leere Ordner aufräumen, höchstens bis zur Mappe; rmdir entfernt nur leere
      for (let dir = path.posix.dirname(rel); dir !== "."; dir = path.posix.dirname(dir)) {
        if (!(await rmdir(this.abs(dir)).then(() => true, () => false))) break;
      }
    });
  }

  async removeJournal(raw: string) {
    const journal = promapJournal(raw);
    await this.exclusive(journal, async () => {
      await this.trash(journal);
      await this.db.query(
        `UPDATE promap_files SET deleted = true, content = NULL, search = NULL, modified = clock_timestamp()
         WHERE starts_with(path, $1) AND NOT deleted`, [`${journal}/`]);
      await this.db.query("DELETE FROM promap_shown WHERE journal = $1", [journal]);
    });
  }

  // ---------- Jokesch-App ----------

  /**
   * Häkchen setzen oder löschen. `projectId` ordnet die Mappe einem Projekt zu, `null` löst sie davon, ohne Angabe
   * bleibt die Zuordnung. Antwort `undefined`: Das Projekt ist archiviert oder für diesen Benutzer nicht da.
   */
  async setVisible(user: AppUser, raw: string, visible: boolean, projectId?: string | null) {
    const journal = promapJournal(raw);
    if (!visible) {
      await this.db.query("DELETE FROM promap_shown WHERE journal = $1", [journal]);
    } else if (projectId) {
      // FOR SHARE: wartet auf ein Archivieren, das gerade läuft
      const r = await this.db.query(
        `WITH project AS (
           SELECT p.id FROM projects p WHERE p.id = $2 AND p.status <> '${ARCHIVED}' AND ${visibleWhere(user, "$3")} FOR SHARE)
         INSERT INTO promap_shown (journal, project_id) SELECT $1, id FROM project
         ON CONFLICT (journal) DO UPDATE SET project_id = EXCLUDED.project_id`,
        [journal, projectId, user.id]);
      if (!r.rowCount) return undefined;
    } else {
      await this.db.query(
        `INSERT INTO promap_shown (journal) VALUES ($1)
         ON CONFLICT (journal) ${projectId === null ? "DO UPDATE SET project_id = NULL" : "DO NOTHING"}`,
        [journal]);
    }
    const now = (await this.db.query(`SELECT project_id AS "projectId" FROM promap_shown WHERE journal = $1`, [journal])).rows[0];
    return { id: journal, visible: Boolean(now), projectId: (now?.projectId ?? null) as string | null };
  }

  /** IDs aller Mappen mit Häkchen */
  async visibleIds(): Promise<string[]> {
    return (await this.db.query("SELECT journal FROM promap_shown ORDER BY journal")).rows.map((r) => r.journal);
  }

  /** Mappen mit Häkchen, nicht in ProMap archiviert, ohne Projekt oder in einem, das dieser Benutzer sieht */
  async shown(user: AppUser): Promise<ProMapSummary[]> {
    return this.summaries(await this.shownIds(user));
  }

  private async shownIds(user: AppUser): Promise<string[]> {
    const r = await this.db.query(
      `SELECT s.journal FROM promap_shown s
         JOIN promap_files f ON f.path = s.journal || '/mappe.json' AND NOT f.deleted
         LEFT JOIN projects p ON p.id = s.project_id
       WHERE f.content->>'archived' IS DISTINCT FROM 'true' AND (s.project_id IS NULL OR ${visibleWhere(user, "$1")})
       ORDER BY s.journal`, [user.id]);
    return r.rows.map((row) => row.journal);
  }

  /**
   * Sucht in den Mappen, die `shown` zeigt. Jedes Wort muss in den Angaben zur Mappe oder auf einer ihrer Seiten
   * stehen. Zuletzt geänderte Mappen kommen zuerst.
   */
  async search(user: AppUser, query: string): Promise<{ journals: ProMapSummary[]; complete: boolean }> {
    const words = [...new Set(searchKey(query).split(/\s+/).filter(Boolean))];
    if (!words.length) return { journals: [], complete: true };
    const all = words.map((_, i) => `bool_or(strpos(search, $${i + 2}) > 0)`).join(" AND ");
    const r = await this.db.query(
      `SELECT split_part(path, '/', 1) AS id FROM promap_files
       WHERE search IS NOT NULL AND NOT deleted AND split_part(path, '/', 1) = ANY($1)
       GROUP BY 1 HAVING ${all} ORDER BY max(modified) DESC LIMIT ${SEARCH_LIMIT + 1}`,
      [await this.shownIds(user), ...words]);
    const ids = r.rows.map((row) => row.id as string);
    return { journals: await this.summaries(ids.slice(0, SEARCH_LIMIT), words), complete: ids.length <= SEARCH_LIMIT };
  }

  private async summaries(ids: string[], words: string[] = []): Promise<ProMapSummary[]> {
    if (!ids.length) return [];
    const r = await this.db.query(
      `SELECT path, split_part(path, '/', 1) AS id, size::float8 AS size, modified, content, search,
         (SELECT s.project_id FROM promap_shown s WHERE s.journal = split_part(path, '/', 1)) AS "projectId"
       FROM promap_files WHERE split_part(path, '/', 1) = ANY($1) AND NOT deleted
         AND (content IS NOT NULL OR path LIKE '%/vorschau.png' OR (cardinality($2::text[]) > 0 AND path LIKE '%/erkannt.txt'))`,
      [ids, words]);
    const files = new Map(r.rows.map((row) => [row.path as string, row]));
    return ids.flatMap((id) => {
      const meta = files.get(`${id}/mappe.json`);
      if (!meta) return [];
      const { pageIds, ...m } = describe(meta.content);
      // Wörter wie der Kundenname stehen schon in den Angaben zur Mappe und zeichnen keine Seite aus
      const onPage = words.filter((w) => !(meta.search ?? "").includes(w));
      const pages = pageIds.flatMap((page, i) => {
        const preview = files.get(`${id}/seiten/${page}/vorschau.png`);
        if (!preview) return [];
        const found: string = files.get(`${id}/seiten/${page}/erkannt.txt`)?.search ?? "";
        return [{
          number: i + 1, path: preview.path as string, size: preview.size as number, modifiedAt: preview.modified as string,
          hit: onPage.some((w) => found.includes(w)),
        }];
      });
      return [{ id, ...m, projectId: meta.projectId as string | null, pages }];
    });
  }

  /** Trägt den Suchtext für Dateien nach, die vor Einführung der Suche gespeichert wurden. */
  async indexMissing() {
    const r = await this.db.query(
      `SELECT path, sha256 FROM promap_files
       WHERE search IS NULL AND NOT deleted AND (path LIKE '%/mappe.json' OR path LIKE '%/erkannt.txt')`);
    let failed = 0;
    for (const { path: rel, sha256 } of r.rows) {
      try {
        const found = searchText(rel, await readFile(this.abs(rel), "utf8"));
        // Nur wenn die Datei inzwischen nicht neu gespeichert wurde
        await this.db.query("UPDATE promap_files SET search = $2 WHERE path = $1 AND sha256 = $3 AND search IS NULL", [rel, found, sha256]);
      } catch {
        failed++;
      }
    }
    return { indexed: r.rows.length - failed, failed };
  }

  /** Löscht endgültig, was länger als 30 Tage im Papierkorb oder unter den alten Fassungen liegt. */
  async cleanup(now = new Date()) {
    const oldest = day(new Date(now.getTime() - PROMAP_KEEP_DAYS * 86_400_000));
    for (const folder of [TRASH, OLD]) {
      for (const name of await readdir(this.abs(folder)).catch(() => [])) {
        if (/^\d{4}-\d{2}-\d{2}$/.test(name) && name < oldest) await rm(this.abs(`${folder}/${name}`), { recursive: true, force: true });
      }
    }
    // Reste abgebrochener Uploads, z. B. nach einem Neustart
    for (const name of await readdir(this.root).catch(() => [])) {
      if (!name.startsWith(UPLOAD_PREFIX)) continue;
      const s = await lstat(this.abs(name)).catch(() => undefined);
      if (s && now.getTime() - s.mtimeMs > 86_400_000) await rm(this.abs(name), { force: true });
    }
  }
}

async function readJson(file: string): Promise<string> {
  const text = await readFile(file, "utf8");
  try {
    const value: unknown = JSON.parse(text);
    if (value && typeof value === "object" && !Array.isArray(value)) return text;
  } catch {
    // Meldung unten
  }
  throw new StorageError("mappe.json ist kein gültiges JSON");
}
