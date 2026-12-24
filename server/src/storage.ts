import { createReadStream, createWriteStream } from "node:fs";
import { lstat, mkdir, open, readdir, rename, rm, rmdir, stat } from "node:fs/promises";
import path from "node:path";
import { pipeline } from "node:stream/promises";
import type { Readable } from "node:stream";
import { randomBytes } from "node:crypto";

export class StorageError extends Error {
  constructor(message: string, readonly status = 400) {
    super(message);
  }
}

export interface FileEntry {
  name: string;
  path: string;
  isFolder: boolean;
  size: number;
  modifiedAt: string;
}

/** Macht einen einzelnen Namensteil dateisystem-tauglich (auch für Windows-Netzlaufwerke). */
export function safeName(name: string): string {
  const cleaned = name
    .normalize("NFC")
    .replace(/[\u0000-\u001f<>:"/\\|?*]/g, " ")
    .replace(/\s+/g, " ")
    .trim()
    .replace(/[. ]+$/, "")
    .slice(0, 120);
  if (!cleaned || cleaned === "." || cleaned === "..") throw new StorageError("Ungültiger Name");
  return cleaned;
}

/** Zerlegt einen relativen Pfad und prüft jeden Teil. "" bedeutet: Projektwurzel. */
export function safeRelative(rel: string | undefined): string {
  if (!rel) return "";
  const parts = rel.split(/[/\\]+/).filter((p) => p !== "" && p !== ".");
  if (parts.some((p) => p === "..")) throw new StorageError("Ungültiger Pfad");
  return parts.map(safeName).join("/");
}

/** Bereich „Daten“: fester Ordner auf oberster Ebene der Freigabe, neben den Kundenordnern der Projekte. */
export const DATA_FOLDER = "Daten";

/** Archivierte Projekte: „Archiv/<Kunde>/<Projekt>“ auf oberster Ebene der Freigabe. */
export const ARCHIVE_FOLDER = "Archiv";

/** Mappen der iPad-App ProMap, verwaltet von `ProMapStore` (promap.ts). */
export const PROMAP_FOLDER = "ProMap";

/** Ordner im Projekt (oder unter „Daten“) für ersetzte Dateien, damit beim Überschreiben nichts verloren geht. */
export const OLD_VERSIONS_FOLDER = "Alte Fassungen";

/** „bild.jpg“ → „bild 2026-12-24 06.30.jpg“ (deutsche Zeit) */
const oldName = (file: string) => {
  const ext = path.posix.extname(file);
  const time = new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Berlin", dateStyle: "short", timeStyle: "short" }).format(new Date());
  return `${file.slice(0, file.length - ext.length)} ${time.replace(":", ".")}${ext}`;
};

const RESERVED = [DATA_FOLDER, ARCHIVE_FOLDER, PROMAP_FOLDER].map((n) => n.toLowerCase());

/** Hilfsdateien von Windows, macOS, Office und Unraid, die in der App nichts zu suchen haben. */
const isJunk = (name: string) =>
  name.startsWith(".") || name.startsWith("~$") ||
  ["thumbs.db", "desktop.ini", "$recycle.bin", "system volume information"].includes(name.toLowerCase());

const mime: Record<string, string> = {
  ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".heic": "image/heic", ".gif": "image/gif",
  ".webp": "image/webp", ".pdf": "application/pdf", ".txt": "text/plain; charset=utf-8", ".mp4": "video/mp4",
  ".mov": "video/quicktime", ".m4v": "video/x-m4v", ".zip": "application/zip", ".dwg": "application/acad",
  ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
};
export const contentType = (name: string) => mime[path.extname(name).toLowerCase()] ?? "application/octet-stream";
export const isImage = (name: string) => contentType(name).startsWith("image/");

/** Zum Vergleichen: ohne Unterschied zwischen groß und klein, Umlauten und Akzenten („Gerate“ findet „Geräte“) */
export const searchKey = (text: string) => text.normalize("NFD").replace(/\p{M}/gu, "").replace(/ß/g, "ss").toLowerCase();

/** Projektordner auf dem Server (auf Unraid eine normale Freigabe, auch als Netzlaufwerk nutzbar). */
export class Storage {
  private moving: Promise<unknown> = Promise.resolve();
  private placing: Promise<unknown> = Promise.resolve();

  constructor(readonly root: string) {}

  private abs(rel: string) {
    const full = path.resolve(this.root, rel);
    if (full !== path.resolve(this.root) && !full.startsWith(path.resolve(this.root) + path.sep)) {
      throw new StorageError("Ungültiger Pfad");
    }
    return full;
  }

  private async exists(rel: string) {
    return stat(this.abs(rel)).then(() => true, () => false);
  }

  /**
   * Prüft einen relativen Pfad aus einer Anfrage und gibt ihn so zurück, wie er auf der Platte heißt.
   * Über das Netzlaufwerk entstehen Namen, die `safeName` verändern würde (doppelte Leerzeichen, zerlegte
   * Umlaute vom Mac, sehr lange Namen); vorhandene Einträge behalten deshalb ihren Namen, neue Teile werden bereinigt.
   */
  private async resolve(base: string, rel: string | undefined): Promise<string> {
    const parts = (rel ?? "").split(/[/\\]+/).filter((p) => p !== "" && p !== ".");
    if (parts.some((p) => p === ".." || p.includes("\0"))) throw new StorageError("Ungültiger Pfad");
    const out: string[] = [];
    let missing = false;
    for (const part of parts) {
      const dir = path.posix.join(base, ...out);
      let name = missing ? undefined : await this.entryName(dir, part);
      if (name === undefined) {
        missing = true;
        name = safeName(part);
      }
      out.push(name);
    }
    return out.join("/");
  }

  private async entryName(dir: string, wanted: string): Promise<string | undefined> {
    const info = (name: string) => lstat(this.abs(path.posix.join(dir, name))).catch(() => undefined);
    let name: string | undefined = wanted;
    let s = await info(wanted);
    if (!s) {
      const nfc = wanted.normalize("NFC");
      name = (await readdir(this.abs(dir)).catch(() => [])).find((n) => n.normalize("NFC") === nfc);
      s = name === undefined ? undefined : await info(name);
    }
    // Verknüpfungen könnten aus der Freigabe herausführen
    if (s?.isSymbolicLink()) throw new StorageError("Nicht gefunden", 404);
    return s ? name : undefined;
  }

  /** Legt "<Kunde>/<Projekt>" mit Unterordnern an und gibt den relativen Pfad zurück. */
  async createProjectFolder(customer: string, project: string, subfolders: string[]): Promise<string> {
    let top = safeName(customer);
    // Ein Kunde, der zufällig „Daten“, „Archiv“ oder „ProMap“ heißt, darf nicht in diesen festen Ordnern landen
    if (RESERVED.includes(top.toLowerCase())) top += " (Kunde)";
    const base = `${top}/${safeName(project)}`;
    await mkdir(this.abs(path.posix.dirname(base)), { recursive: true });
    let rel = base;
    // mkdir ohne „recursive“ schlägt bei belegtem Namen fehl: Zwei gleichnamige Projekte teilen sich nie einen Ordner
    for (let n = 2; ; n++) {
      try {
        await mkdir(this.abs(rel));
        break;
      } catch (e) {
        if ((e as NodeJS.ErrnoException).code !== "EEXIST") throw e;
        rel = `${base} (${n})`;
      }
    }
    for (const f of subfolders) await mkdir(this.abs(`${rel}/${safeName(f)}`), { recursive: true });
    return rel;
  }

  /** Verschiebt einen Projektordner ins Archiv und gibt den neuen Pfad zurück. */
  archiveProjectFolder(folder: string) {
    return this.moveProjectFolder(folder, `${ARCHIVE_FOLDER}/${folder}`);
  }

  /** Holt einen Projektordner aus dem Archiv an seinen alten Platz zurück. */
  restoreProjectFolder(folder: string) {
    const prefix = `${ARCHIVE_FOLDER}/`;
    return this.moveProjectFolder(folder, folder.startsWith(prefix) ? folder.slice(prefix.length) : folder);
  }

  /**
   * Benennt einen Projektordner innerhalb der Freigabe um. Vorhandenes wird nie überschrieben:
   * Ist das Ziel belegt, wird " (2)" usw. angehängt. Verschoben wird immer nur ein Ordner zur Zeit,
   * damit sich Prüfung und Umbenennen nicht überschneiden.
   */
  moveProjectFolder(from: string, to: string): Promise<string> {
    const run = this.moving.then(async () => {
      if (from === to) return from;
      const source = await lstat(this.abs(from)).catch(() => undefined);
      if (!source?.isDirectory()) {
        throw new StorageError(`Der Projektordner „${from}“ wurde auf dem Server nicht gefunden.`, 409);
      }
      let target = to;
      for (let n = 2; await this.exists(target); n++) target = `${to} (${n})`;
      await mkdir(this.abs(path.posix.dirname(target)), { recursive: true });
      try {
        await rename(this.abs(from), this.abs(target));
      } catch {
        throw new StorageError("Der Projektordner ließ sich nicht verschieben. Ist noch eine Datei daraus geöffnet?", 409);
      }
      // Kundenordner aufräumen; rmdir entfernt nur leere Ordner
      const parent = path.posix.dirname(from);
      if (parent !== ".") await rmdir(this.abs(parent)).catch(() => {});
      return target;
    });
    this.moving = run.catch(() => {});
    return run;
  }

  async list(projectFolder: string, sub = ""): Promise<FileEntry[]> {
    const inside = await this.resolve(projectFolder, sub);
    const rel = path.posix.join(projectFolder, inside);
    let entries;
    try {
      entries = await readdir(this.abs(rel), { withFileTypes: true });
    } catch {
      throw new StorageError("Ordner nicht gefunden", 404);
    }
    const out: FileEntry[] = [];
    for (const e of entries) {
      if (isJunk(e.name) || e.isSymbolicLink()) continue;
      // Kann gerade über das Netzlaufwerk umbenannt oder gelöscht worden sein
      const s = await stat(this.abs(`${rel}/${e.name}`)).catch(() => undefined);
      if (!s) continue;
      out.push({
        name: e.name,
        path: path.posix.join(inside, e.name),
        isFolder: e.isDirectory(),
        size: e.isDirectory() ? 0 : s.size,
        modifiedAt: s.mtime.toISOString(),
      });
    }
    return out.sort((a, b) => Number(b.isFolder) - Number(a.isFolder) || a.name.localeCompare(b.name, "de"));
  }

  /**
   * Verschiebt `from` auf den Namen `wanted`; ist er belegt, wird " (2)" usw. angehängt. Der Name wird vorher fest
   * belegt (`wx` schlägt fehl, wenn es ihn schon gibt), damit auch gleichzeitig über das Netzlaufwerk
   * angelegte Dateien nie überschrieben werden.
   */
  private async place(from: string, wanted: string): Promise<string> {
    const ext = path.posix.extname(wanted);
    const stem = wanted.slice(0, wanted.length - ext.length);
    for (let n = 1; ; n++) {
      const target = n === 1 ? wanted : `${stem} (${n})${ext}`;
      try {
        await (await open(this.abs(target), "wx")).close();
      } catch (e) {
        if ((e as NodeJS.ErrnoException).code === "EEXIST") continue;
        throw e;
      }
      try {
        await rename(this.abs(from), this.abs(target));
        return target;
      } catch (e) {
        await rm(this.abs(target), { force: true });
        throw e;
      }
    }
  }

  /** Hebt eine Datei, die gleich ersetzt wird, unter „Alte Fassungen“ auf. */
  private async keepOld(projectFolder: string, rel: string) {
    const target = path.posix.join(projectFolder, OLD_VERSIONS_FOLDER, path.posix.dirname(rel), oldName(path.posix.basename(rel)));
    await mkdir(this.abs(path.posix.dirname(target)), { recursive: true });
    return this.place(path.posix.join(projectFolder, rel), target);
  }

  /**
   * Speichert eine Datei; gibt es den Namen schon, wird " (2)" usw. angehängt.
   * Mit `replace` wird eine vorhandene Datei gleichen Namens ersetzt (z. B. Foto mit Markierungen);
   * die bisherige Fassung bleibt unter „Alte Fassungen“ liegen und wird dort selbst nie ersetzt.
   */
  async save(projectFolder: string, filePath: string, data: Readable, maxBytes: number, replace = false): Promise<FileEntry> {
    const rel = await this.resolve(projectFolder, filePath);
    if (!rel) throw new StorageError("Dateiname fehlt");
    const dir = path.posix.dirname(rel) === "." ? "" : path.posix.dirname(rel);
    await mkdir(this.abs(path.posix.join(projectFolder, dir)), { recursive: true });
    const wanted = path.posix.join(projectFolder, rel);
    const existing = () => stat(this.abs(wanted)).catch(() => undefined);
    replace &&= rel.split("/")[0]!.toLowerCase() !== OLD_VERSIONS_FOLDER.toLowerCase();
    if (replace && (await existing())?.isDirectory()) throw new StorageError("Dort liegt ein Ordner", 409);
    const tmpRel = path.posix.join(projectFolder, dir, `.upload-${randomBytes(6).toString("hex")}`);
    const tmp = this.abs(tmpRel);
    let target: string;
    let size = 0;
    try {
      await pipeline(
        data,
        async function* (source) {
          for await (const chunk of source as AsyncIterable<Buffer>) {
            size += chunk.length;
            if (size > maxBytes) throw new StorageError("Datei ist zu groß", 413);
            yield chunk;
          }
        },
        createWriteStream(tmp),
      );
      // Nacheinander: Zwei gleichzeitige Ersetzungen sollen sich nicht gegenseitig die alte Fassung wegnehmen
      const run = this.placing.then(async () => {
        const old = replace && (await existing())?.isFile() ? await this.keepOld(projectFolder, rel) : undefined;
        try {
          return await this.place(tmpRel, wanted);
        } catch (e) {
          if (old) await rename(this.abs(old), this.abs(wanted)).catch(() => {});
          throw e;
        }
      });
      this.placing = run.catch(() => {});
      target = await run;
    } catch (e) {
      await rm(tmp, { force: true });
      throw e;
    }
    const s = await stat(this.abs(target));
    const name = path.posix.basename(target);
    return { name, path: path.posix.join(dir, name), isFolder: false, size: s.size, modifiedAt: s.mtime.toISOString() };
  }

  async open(projectFolder: string, filePath: string) {
    const rel = await this.resolve(projectFolder, filePath);
    const full = this.abs(path.posix.join(projectFolder, rel));
    const s = await stat(full).catch(() => undefined);
    if (!rel || !s || !s.isFile()) throw new StorageError("Datei nicht gefunden", 404);
    return { stream: createReadStream(full), size: s.size, name: path.posix.basename(rel), type: contentType(rel) };
  }

  async remove(projectFolder: string, filePath: string) {
    const rel = await this.resolve(projectFolder, filePath);
    if (!rel) throw new StorageError("Projektordner kann nicht gelöscht werden");
    const full = this.abs(path.posix.join(projectFolder, rel));
    const s = await stat(full).catch(() => undefined);
    if (!s) throw new StorageError("Nicht gefunden", 404);
    await rm(full, { recursive: true });
  }

  async createFolder(projectFolder: string, folderPath: string) {
    const rel = await this.resolve(projectFolder, folderPath);
    if (!rel) throw new StorageError("Ordnername fehlt");
    await mkdir(this.abs(path.posix.join(projectFolder, rel)), { recursive: true });
  }

  /**
   * Sucht Ordner und Dateien nach dem Namen, auch in allen Unterordnern. Bricht nach `limit` Treffern oder
   * `maxMs` ab (`complete: false`), damit eine riesige Freigabe den Server nicht aufhält.
   */
  async search(folder: string, query: string, limit = 200, maxMs = 10_000): Promise<{ files: FileEntry[]; complete: boolean }> {
    const words = searchKey(query).split(/\s+/).filter(Boolean);
    const files: FileEntry[] = [];
    const end = Date.now() + maxMs;
    // Ebene für Ebene: Treffer weit oben kommen zuerst
    let level = [""];
    while (level.length) {
      const next: string[] = [];
      for (const dir of level) {
        if (Date.now() > end) return { files, complete: false };
        const entries = await readdir(this.abs(path.posix.join(folder, dir)), { withFileTypes: true }).catch(() => []);
        for (const e of entries.sort((a, b) => a.name.localeCompare(b.name, "de"))) {
          if (isJunk(e.name) || e.isSymbolicLink()) continue;
          const rel = path.posix.join(dir, e.name);
          if (e.isDirectory()) next.push(rel);
          const name = searchKey(e.name);
          if (!words.every((w) => name.includes(w))) continue;
          const s = await stat(this.abs(path.posix.join(folder, rel))).catch(() => undefined);
          if (!s) continue;
          if (files.length >= limit) return { files, complete: false };
          files.push({ name: e.name, path: rel, isFolder: e.isDirectory(), size: e.isDirectory() ? 0 : s.size, modifiedAt: s.mtime.toISOString() });
        }
      }
      level = next;
    }
    return { files, complete: true };
  }

  /** Alle Dateien unterhalb eines Ordners (für die Kunden-Seite), ohne die alten Fassungen ersetzter Dateien. */
  async listRecursive(projectFolder: string, sub: string): Promise<FileEntry[]> {
    const out: FileEntry[] = [];
    const walk = async (dir: string) => {
      for (const e of await this.list(projectFolder, dir)) {
        if (e.path === OLD_VERSIONS_FOLDER) continue;
        if (e.isFolder) await walk(e.path);
        else out.push(e);
      }
    };
    await walk(sub);
    return out;
  }
}

/** Dateiname für Content-Disposition (RFC 5987). */
export function disposition(name: string, inline = false) {
  const ascii = name.replace(/[^\x20-\x7e]/g, "_").replace(/"/g, "'");
  return `${inline ? "inline" : "attachment"}; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(name)}`;
}
