import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { Readable } from "node:stream";
import { z } from "zod";
import { managesProjects, requireRight } from "../auth.js";
import type { Db } from "../db.js";
import { holdsFinishedNote } from "../finished-notes.js";
import { onlyRawBody } from "../upload.js";
import { disposition, isImage, type Storage } from "../storage.js";

type FileReq = { Querystring: { path?: string; replace?: string } };

/**
 * Dateien und Ordner unter `prefix` (ein Projekt oder der Bereich „Daten“).
 * `folderOf` liefert den Ordner auf der Freigabe oder antwortet selbst (kein Zugriff) und gibt nichts zurück.
 * Abgeschlossene Lieferscheine lassen sich hier weder ersetzen noch löschen.
 */
export function fileRoutes(
  app: FastifyInstance,
  db: Db,
  prefix: string,
  storage: Storage,
  maxUploadBytes: number,
  folderOf: (req: FastifyRequest, reply: FastifyReply) => Promise<string | undefined>,
) {
  const locked = async (folder: string, path?: string) => holdsFinishedNote(db, folder, await storage.resolve(folder, path));

  /** Inhalt eines Ordners, z. B. ?path=Fotos */
  app.get<FileReq>(`${prefix}/files`, async (req, reply) => {
    const folder = await folderOf(req as FastifyRequest, reply);
    if (!folder) return;
    return storage.list(folder, req.query.path);
  });

  /** Ordner und Dateien suchen, deren Name alle Wörter enthält, auch in Unterordnern: ?q=anleitung denon */
  app.get<{ Querystring: { q?: string } }>(`${prefix}/files/search`, async (req, reply) => {
    const folder = await folderOf(req as FastifyRequest, reply);
    if (!folder) return;
    return storage.search(folder, z.string().trim().min(1).max(100).parse(req.query.q));
  });

  /** Datei herunterladen bzw. anzeigen: ?path=Fotos/bild.jpg */
  app.get<FileReq>(`${prefix}/files/content`, async (req, reply) => {
    const folder = await folderOf(req as FastifyRequest, reply);
    if (!folder) return;
    const f = await storage.open(folder, req.query.path ?? "");
    return reply
      .header("content-type", f.type)
      .header("content-length", f.size)
      .header("content-disposition", disposition(f.name, isImage(f.name)))
      .send(f.stream);
  });

  /**
   * Datei hochladen: Rohdaten als application/octet-stream, Ziel in ?path=Fotos/bild.jpg.
   * ?replace=1 ersetzt eine vorhandene Datei (bearbeitetes Foto), sonst wird „(2)“ angehängt.
   */
  app.put<FileReq>(`${prefix}/files`, { bodyLimit: maxUploadBytes, onRequest: onlyRawBody }, async (req, reply) => {
    const folder = await folderOf(req as FastifyRequest, reply);
    if (!folder) return;
    if (!req.body || typeof (req.body as { pipe?: unknown }).pipe !== "function") {
      return reply.code(415).send({ error: "Bitte als application/octet-stream senden" });
    }
    const replace = req.query.replace === "1" || req.query.replace === "true";
    if (replace && (await locked(folder, req.query.path))) {
      return reply.code(409).send({ error: "Ein abgeschlossener Lieferschein lässt sich nicht ersetzen. Bitte unter einem anderen Namen speichern." });
    }
    const entry = await storage.save(folder, req.query.path ?? "", req.body as Readable, maxUploadBytes, replace);
    return reply.code(201).send(entry);
  });

  /** Neuen Unterordner anlegen: { path: "Fotos/Tag 1" } */
  app.post(`${prefix}/folders`, async (req, reply) => {
    const folder = await folderOf(req, reply);
    if (!folder) return;
    const b = z.object({ path: z.string().min(1) }).parse(req.body);
    await storage.createFolder(folder, b.path);
    return reply.code(201).send({ ok: true });
  });

  /** Datei oder Ordner löschen: nur wer Projekte verwalten darf. */
  app.delete<FileReq>(`${prefix}/files`, { preHandler: requireRight(managesProjects) }, async (req, reply) => {
    const folder = await folderOf(req as FastifyRequest, reply);
    if (!folder) return;
    if (await locked(folder, req.query.path)) {
      return reply.code(409).send({ error: "Abgeschlossene Lieferscheine lassen sich nicht löschen, auch nicht mit ihrem Ordner." });
    }
    await storage.remove(folder, req.query.path ?? "");
    return { ok: true };
  });
}
