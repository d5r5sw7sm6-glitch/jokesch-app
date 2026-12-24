import type { FastifyInstance } from "fastify";
import type { Readable } from "node:stream";
import { z } from "zod";
import { editsProMap, requireRight } from "../auth.js";
import { PROMAP_MAX_BYTES, type ProMapStore } from "../promap.js";
import { disposition, isImage } from "../storage.js";
import { onlyRawBody } from "../upload.js";

type PathReq = { Querystring: { path?: string } };

const changesQuery = z.object({ since: z.iso.datetime({ offset: true, error: "„since“ muss eine ISO-Zeit sein" }).optional() });

/** Prüfsumme aus If-Match, mit oder ohne Anführungszeichen */
const ifMatch = z.string().trim().toLowerCase()
  .regex(/^"?[0-9a-f]{64}"?$/, "If-Match muss die SHA-256-Prüfsumme der alten Fassung sein")
  .transform((v) => v.replaceAll('"', "")).optional();

/** Mappen der iPad-App ProMap: Ansehen dürfen alle angemeldeten, ändern nur wer `canEditProMap` hat (auch bei Admins). */
export function promapRoutes(app: FastifyInstance, store: ProMapStore) {
  const mayEdit = requireRight(editsProMap);

  app.get("/promap/me", async (req) => ({ canEdit: editsProMap(req.user) }));

  app.get("/promap/journals", async () => store.journals());

  app.get("/promap/changes", async (req) => store.changes(changesQuery.parse(req.query).since));

  app.get<PathReq>("/promap/files/content", async (req, reply) => {
    const f = await store.open(req.query.path);
    return reply
      .header("content-type", f.type)
      .header("content-length", f.size)
      .header("content-disposition", disposition(f.name, isImage(f.name)))
      .send(f.stream);
  });

  // ---------- Jokesch-App: Häkchen, Projektliste und Suche ----------

  /** IDs aller Mappen mit Häkchen „In der Jokesch-App zeigen“, für die Übersicht in ProMap */
  app.get("/promap/visible", async () => store.visibleIds());

  /** Häkchen setzen und die Mappe einem Projekt der Jokesch-App zuordnen */
  app.put<{ Params: { id: string } }>("/promap/journals/:id/visibility", { preHandler: mayEdit }, async (req, reply) => {
    const b = z.object({ visible: z.boolean(), projectId: z.uuid().nullish() }).parse(req.body);
    const r = await store.setVisible(req.user, req.params.id, b.visible, b.projectId);
    return r ?? reply.code(404).send({ error: "Projekt nicht gefunden oder archiviert" });
  });

  app.get("/promap/shown", async (req) => store.shown(req.user));

  app.get<{ Querystring: { q?: string } }>("/promap/search", async (req) =>
    store.search(req.user, z.string().trim().min(2, "Bitte mindestens 2 Zeichen eingeben").max(100).parse(req.query.q ?? "")));

  // Recht und Art des Inhalts schon vor dem Hochladen prüfen
  app.put<PathReq>("/promap/files", { bodyLimit: PROMAP_MAX_BYTES, onRequest: [mayEdit, onlyRawBody] }, async (req, reply) => {
    if (!req.body) return reply.code(400).send({ error: "Inhalt fehlt" });
    const r = await store.save(req.query.path, req.body as Readable, ifMatch.parse(req.headers["if-match"]));
    if (!r.ok) {
      return reply.code(409).send({ error: "Die Datei wurde inzwischen geändert.", sha256: r.sha256 });
    }
    return r.file;
  });

  app.delete<PathReq>("/promap/files", { preHandler: mayEdit }, async (req) => {
    await store.removeFile(req.query.path);
    return { ok: true };
  });

  app.delete<{ Params: { id: string } }>("/promap/journals/:id", { preHandler: mayEdit }, async (req) => {
    await store.removeJournal(req.params.id);
    return { ok: true };
  });
}
