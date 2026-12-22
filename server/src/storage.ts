import { createReadStream, createWriteStream } from "node:fs";
import { mkdir, readdir, rename, rm, stat } from "node:fs/promises";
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

const mime: Record<string, string> = {
  ".jpg": "image/jpeg", ".jpeg": "image/jpeg", ".png": "image/png", ".heic": "image/heic", ".gif": "image/gif",
  ".webp": "image/webp", ".pdf": "application/pdf", ".txt": "text/plain; charset=utf-8", ".mp4": "video/mp4",
  ".mov": "video/quicktime", ".zip": "application/zip", ".dwg": "application/acad",
  ".docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
};
export const contentType = (name: string) => mime[path.extname(name).toLowerCase()] ?? "application/octet-stream";
export const isImage = (name: string) => contentType(name).startsWith("image/");

/** Projektordner auf dem Server (auf Unraid eine normale Freigabe, auch als Netzlaufwerk nutzbar). */
export class Storage {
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

  /** Legt "<Kunde>/<Projekt>" mit Unterordnern an und gibt den relativen Pfad zurück. */
  async createProjectFolder(customer: string, project: string, subfolders: string[]): Promise<string> {
    const base = `${safeName(customer)}/${safeName(project)}`;
    let rel = base;
    for (let n = 2; await this.exists(rel); n++) rel = `${base} (${n})`;
    for (const f of subfolders) await mkdir(this.abs(`${rel}/${safeName(f)}`), { recursive: true });
    await mkdir(this.abs(rel), { recursive: true });
    return rel;
  }

  async list(projectFolder: string, sub = ""): Promise<FileEntry[]> {
    const rel = path.posix.join(projectFolder, safeRelative(sub));
    let entries;
    try {
      entries = await readdir(this.abs(rel), { withFileTypes: true });
    } catch {
      throw new StorageError("Ordner nicht gefunden", 404);
    }
    const out: FileEntry[] = [];
    for (const e of entries) {
      if (e.name.startsWith(".")) continue;
      const s = await stat(this.abs(`${rel}/${e.name}`));
      out.push({
        name: e.name,
        path: path.posix.join(safeRelative(sub), e.name),
        isFolder: e.isDirectory(),
        size: e.isDirectory() ? 0 : s.size,
        modifiedAt: s.mtime.toISOString(),
      });
    }
    return out.sort((a, b) => Number(b.isFolder) - Number(a.isFolder) || a.name.localeCompare(b.name, "de"));
  }

  /**
   * Speichert eine Datei; gibt es den Namen schon, wird " (2)" usw. angehängt.
   * Mit `replace` wird eine vorhandene Datei gleichen Namens ersetzt (z. B. Foto mit Markierungen).
   */
  async save(projectFolder: string, filePath: string, data: Readable, maxBytes: number, replace = false): Promise<FileEntry> {
    const rel = safeRelative(filePath);
    if (!rel) throw new StorageError("Dateiname fehlt");
    const dir = path.posix.dirname(rel) === "." ? "" : path.posix.dirname(rel);
    const ext = path.posix.extname(rel);
    const stem = path.posix.basename(rel, ext);
    await mkdir(this.abs(path.posix.join(projectFolder, dir)), { recursive: true });
    let name = `${stem}${ext}`;
    if (replace) {
      const existing = await stat(this.abs(path.posix.join(projectFolder, dir, name))).catch(() => undefined);
      if (existing?.isDirectory()) throw new StorageError("Dort liegt ein Ordner", 409);
    } else {
      for (let n = 2; await this.exists(path.posix.join(projectFolder, dir, name)); n++) name = `${stem} (${n})${ext}`;
    }
    const target = path.posix.join(projectFolder, dir, name);
    const tmp = this.abs(path.posix.join(projectFolder, dir, `.upload-${randomBytes(6).toString("hex")}`));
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
      await rename(tmp, this.abs(target));
    } catch (e) {
      await rm(tmp, { force: true });
      throw e;
    }
    const s = await stat(this.abs(target));
    return { name, path: path.posix.join(dir, name), isFolder: false, size: s.size, modifiedAt: s.mtime.toISOString() };
  }

  async open(projectFolder: string, filePath: string) {
    const rel = safeRelative(filePath);
    const full = this.abs(path.posix.join(projectFolder, rel));
    const s = await stat(full).catch(() => undefined);
    if (!rel || !s || !s.isFile()) throw new StorageError("Datei nicht gefunden", 404);
    return { stream: createReadStream(full), size: s.size, name: path.posix.basename(rel), type: contentType(rel) };
  }

  async remove(projectFolder: string, filePath: string) {
    const rel = safeRelative(filePath);
    if (!rel) throw new StorageError("Projektordner kann nicht gelöscht werden");
    const full = this.abs(path.posix.join(projectFolder, rel));
    const s = await stat(full).catch(() => undefined);
    if (!s) throw new StorageError("Nicht gefunden", 404);
    await rm(full, { recursive: true });
  }

  async createFolder(projectFolder: string, folderPath: string) {
    const rel = safeRelative(folderPath);
    if (!rel) throw new StorageError("Ordnername fehlt");
    await mkdir(this.abs(path.posix.join(projectFolder, rel)), { recursive: true });
  }

  /** Alle Dateien unterhalb eines Ordners (für die Kunden-Seite). */
  async listRecursive(projectFolder: string, sub: string): Promise<FileEntry[]> {
    const out: FileEntry[] = [];
    const walk = async (dir: string) => {
      for (const e of await this.list(projectFolder, dir)) {
        if (e.isFolder) await walk(e.path);
        else out.push(e);
      }
    };
    await walk(safeRelative(sub));
    return out;
  }
}

/** Dateiname für Content-Disposition (RFC 5987). */
export function disposition(name: string, inline = false) {
  const ascii = name.replace(/[^\x20-\x7e]/g, "_").replace(/"/g, "'");
  return `${inline ? "inline" : "attachment"}; filename="${ascii}"; filename*=UTF-8''${encodeURIComponent(name)}`;
}
