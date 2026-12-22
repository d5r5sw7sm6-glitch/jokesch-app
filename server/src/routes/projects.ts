import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { managesMembers, managesProjects, requireRight, seesAllProjects, type AppUser } from "../auth.js";
import { tx, type Db } from "../db.js";
import { hashPassword, newToken } from "../password.js";
import { disposition, isImage, StorageError, type Storage } from "../storage.js";

const columns = `p.id, p.customer_id AS "customerId", c.name AS "customerName", p.name, p.description,
  p.status, p.all_members AS "allMembers", p.folder, p.created_by AS "createdBy", p.created_at AS "createdAt",
  COALESCE((SELECT array_agg(m.user_id) FROM project_members m WHERE m.project_id = p.id), '{}') AS "memberIds",
  COALESCE((SELECT json_agg(json_build_object('id', k.id, 'role', k.role, 'name', k.name, 'company', k.company,
      'phone', k.phone, 'email', k.email, 'notes', k.notes) ORDER BY k.created_at)
    FROM project_contacts k WHERE k.project_id = p.id), '[]') AS "contacts"`;

const contactRoles = ["architekt", "bauleitung", "elektriker", "schreiner", "trockenbauer", "maler",
  "installateur", "innenarchitekt", "sonstige"] as const;

const contactBody = z.object({
  role: z.enum(contactRoles),
  name: z.string().trim().min(1).max(200),
  company: z.string().trim().max(200).nullish(),
  phone: z.string().trim().max(50).nullish(),
  email: z.string().trim().email().nullish().or(z.literal("")),
  notes: z.string().max(2000).nullish(),
});
type ContactInput = z.infer<typeof contactBody>;

async function insertContacts(c: { query: Db["query"] }, projectId: string, contacts: ContactInput[]) {
  for (const k of contacts) {
    await c.query(
      `INSERT INTO project_contacts (project_id, role, name, company, phone, email, notes)
       VALUES ($1, $2, $3, $4, $5, $6, $7)`,
      [projectId, k.role, k.name, k.company || null, k.phone || null, k.email || null, k.notes || null],
    );
  }
}

/** Projekte, die dieser Mitarbeiter sehen darf. */
export function visibleWhere(user: AppUser, param: string) {
  return seesAllProjects(user)
    ? `(${param}::uuid IS NOT NULL)`
    : `(p.all_members OR p.created_by = ${param}
        OR EXISTS (SELECT 1 FROM project_members m WHERE m.project_id = p.id AND m.user_id = ${param}))`;
}

export interface ProjectRouteOptions {
  storage: Storage;
  folders: string[];
  maxUploadBytes: number;
  publicUrl?: string;
}

export function projectRoutes(app: FastifyInstance, db: Db, opts: ProjectRouteOptions) {
  const { storage, folders } = opts;
  async function load(user: AppUser, id: string) {
    const r = await db.query(
      `SELECT ${columns} FROM projects p JOIN customers c ON c.id = p.customer_id
       WHERE p.id = $1 AND ${visibleWhere(user, "$2")}`,
      [id, user.id],
    );
    return r.rows[0] as
      | { id: string; name: string; allMembers: boolean; folder: string | null; createdBy: string; memberIds: string[] }
      | undefined;
  }

  /** Verwalten darf man nur Projekte, die man auch sieht. */
  async function loadManaged(req: FastifyRequest<{ Params: { id: string } }>, reply: FastifyReply) {
    if (!managesProjects(req.user)) {
      reply.code(403).send({ error: "Keine Berechtigung" });
      return undefined;
    }
    const p = await load(req.user, req.params.id);
    if (!p) reply.code(404).send({ error: "Projekt nicht gefunden" });
    return p;
  }

  app.get("/projects", async (req) => {
    const r = await db.query(
      `SELECT ${columns} FROM projects p JOIN customers c ON c.id = p.customer_id
       WHERE ${visibleWhere(req.user, "$1")} ORDER BY p.created_at DESC`,
      [req.user.id],
    );
    return r.rows;
  });

  app.get<{ Params: { id: string } }>("/projects/:id", async (req, reply) => {
    const p = await load(req.user, req.params.id);
    return p ?? reply.code(404).send({ error: "Projekt nicht gefunden" });
  });

  const createBody = z.object({
    customerId: z.string().uuid(),
    name: z.string().trim().min(1).max(200),
    description: z.string().max(5000).nullish(),
    allMembers: z.boolean().default(false),
    memberIds: z.array(z.string().uuid()).default([]),
    contacts: z.array(contactBody).max(50).default([]),
  });

  app.post("/projects", { preHandler: requireRight(managesProjects) }, async (req, reply) => {
    const b = createBody.parse(req.body);
    // Mitglieder legen nur Admins und Werkstattleiter fest; bei Projektleitern ist zunächst nur der Ersteller Mitglied
    if (!managesMembers(req.user)) {
      b.allMembers = false;
      b.memberIds = [];
    }
    const customer = (await db.query("SELECT name FROM customers WHERE id = $1", [b.customerId])).rows[0];
    if (!customer) return reply.code(400).send({ error: "Kunde nicht gefunden" });

    // 1. Ordner "<Kunde>/<Projekt>" mit Unterordnern auf dem Server anlegen
    const folder = await storage.createProjectFolder(customer.name, b.name, folders);

    // 2. Projekt, Mitglieder und Projekt-Chat speichern
    const projectId = await tx(db, async (c) => {
      const p = await c.query(
        `INSERT INTO projects (customer_id, name, description, all_members, folder, created_by)
         VALUES ($1, $2, $3, $4, $5, $6) RETURNING id`,
        [b.customerId, b.name, b.description ?? null, b.allMembers, folder, req.user.id],
      );
      const id: string = p.rows[0].id;
      const members = [...new Set([...b.memberIds, req.user.id])];
      await c.query(
        `INSERT INTO project_members (project_id, user_id) SELECT $1, u.id FROM users u WHERE u.id = ANY($2::uuid[])`,
        [id, members],
      );
      await c.query(`INSERT INTO chats (kind, project_id) VALUES ('project', $1)`, [id]);
      await insertContacts(c, id, b.contacts);
      return id;
    });
    return reply.code(201).send(await load(req.user, projectId));
  });

  const membersBody = z.object({
    allMembers: z.boolean(),
    memberIds: z.array(z.string().uuid()),
  });

  /** Mitglieder festlegen: Admins und Werkstattleiter. Wer nicht alle Projekte sieht, bleibt selbst Mitglied. */
  app.put<{ Params: { id: string } }>("/projects/:id/members", { preHandler: requireRight(managesMembers) }, async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    const b = membersBody.parse(req.body);
    await tx(db, async (c) => {
      await c.query("UPDATE projects SET all_members = $2 WHERE id = $1", [p.id, b.allMembers]);
      await c.query("DELETE FROM project_members WHERE project_id = $1", [p.id]);
      await c.query(
        `INSERT INTO project_members (project_id, user_id) SELECT $1, u.id FROM users u WHERE u.id = ANY($2::uuid[])`,
        [p.id, [...new Set([...b.memberIds, p.createdBy, ...(seesAllProjects(req.user) ? [] : [req.user.id])])]],
      );
    });
    return load(req.user, p.id);
  });

  /** Beteiligte (Architekt, Handwerker) des Projekts ersetzen. */
  app.put<{ Params: { id: string } }>("/projects/:id/contacts", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    const contacts = z.array(contactBody).max(50).parse(req.body);
    await tx(db, async (c) => {
      await c.query("DELETE FROM project_contacts WHERE project_id = $1", [p.id]);
      await insertContacts(c, p.id, contacts);
    });
    return load(req.user, p.id);
  });

  // ---------- Dateien ----------

  async function projectFolder(req: FastifyRequest<{ Params: { id: string } }>, reply: FastifyReply) {
    const p = await load(req.user, req.params.id);
    if (!p) {
      reply.code(404).send({ error: "Projekt nicht gefunden" });
      return undefined;
    }
    if (!p.folder) {
      reply.code(409).send({ error: "Projekt hat keinen Ordner" });
      return undefined;
    }
    return p.folder;
  }

  type FileReq = { Params: { id: string }; Querystring: { path?: string; replace?: string } };

  /** Inhalt eines Ordners im Projekt, z. B. ?path=Fotos */
  app.get<FileReq>("/projects/:id/files", async (req, reply) => {
    const folder = await projectFolder(req, reply);
    if (!folder) return;
    return storage.list(folder, req.query.path);
  });

  /** Datei herunterladen bzw. anzeigen: ?path=Fotos/bild.jpg */
  app.get<FileReq>("/projects/:id/files/content", async (req, reply) => {
    const folder = await projectFolder(req, reply);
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
  app.put<FileReq>("/projects/:id/files", { bodyLimit: opts.maxUploadBytes }, async (req, reply) => {
    const folder = await projectFolder(req, reply);
    if (!folder) return;
    if (!req.body || typeof (req.body as { pipe?: unknown }).pipe !== "function") {
      return reply.code(415).send({ error: "Bitte als application/octet-stream senden" });
    }
    const replace = req.query.replace === "1" || req.query.replace === "true";
    const entry = await storage.save(folder, req.query.path ?? "", req.body as import("node:stream").Readable, opts.maxUploadBytes, replace);
    return reply.code(201).send(entry);
  });

  /** Neuen Unterordner anlegen: { path: "Fotos/Tag 1" } */
  app.post<{ Params: { id: string } }>("/projects/:id/folders", async (req, reply) => {
    const folder = await projectFolder(req, reply);
    if (!folder) return;
    const b = z.object({ path: z.string().min(1) }).parse(req.body);
    await storage.createFolder(folder, b.path);
    return reply.code(201).send({ ok: true });
  });

  /** Datei oder Ordner löschen: nur wer Projekte verwalten darf. */
  app.delete<FileReq>("/projects/:id/files", { preHandler: requireRight(managesProjects) }, async (req, reply) => {
    const folder = await projectFolder(req, reply);
    if (!folder) return;
    await storage.remove(folder, req.query.path ?? "");
    return { ok: true };
  });

  // ---------- Kunden-Freigaben ----------

  const shareBody = z.object({
    folder: z.string().min(1).default("Kunde"),
    password: z.string().min(6).max(200).optional(),
    expiresInDays: z.number().int().min(1).max(365).optional(),
  });

  const shareColumns = `id, token, folder, expires_at AS "expiresAt", created_at AS "createdAt",
    (password_hash IS NOT NULL) AS "hasPassword"`;

  function shareUrl(req: FastifyRequest, token: string) {
    const base = opts.publicUrl ?? `${req.protocol}://${req.headers.host}`;
    return `${base}/s/${token}`;
  }

  /** Kunden-Freigabe: Link (optional mit Passwort und Ablaufdatum) auf einen Ordner des Projekts. */
  app.post<{ Params: { id: string } }>("/projects/:id/shares", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    if (!p.folder) return reply.code(409).send({ error: "Projekt hat keinen Ordner" });
    const b = shareBody.parse(req.body ?? {});
    const folder = (await storage.list(p.folder, b.folder).then(() => b.folder));
    const token = newToken(18);
    const r = await db.query(
      `INSERT INTO shares (token, project_id, folder, password_hash, expires_at, created_by)
       VALUES ($1, $2, $3, $4, CASE WHEN $5::int IS NULL THEN NULL ELSE now() + make_interval(days => $5::int) END, $6)
       RETURNING ${shareColumns}`,
      [token, p.id, folder, b.password ? await hashPassword(b.password) : null, b.expiresInDays ?? null, req.user.id],
    );
    return reply.code(201).send({ ...r.rows[0], url: shareUrl(req, token) });
  });

  app.get<{ Params: { id: string } }>("/projects/:id/shares", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    const r = await db.query(`SELECT ${shareColumns} FROM shares WHERE project_id = $1 ORDER BY created_at DESC`, [p.id]);
    return r.rows.map((s) => ({ ...s, url: shareUrl(req, s.token) }));
  });

  app.delete<{ Params: { id: string; shareId: string } }>("/projects/:id/shares/:shareId", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    await db.query("DELETE FROM shares WHERE id = $1 AND project_id = $2", [req.params.shareId, p.id]);
    return { ok: true };
  });
}

export { StorageError };
