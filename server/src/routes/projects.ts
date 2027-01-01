import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { managesMembers, managesProjects, requireRight, seesAllProjects, type AppUser } from "../auth.js";
import { tx, type Db } from "../db.js";
import type { News } from "../news.js";
import { refuseChanged, rememberSaved, requestId, takenId } from "../repeats.js";
import { hashPassword, newToken } from "../password.js";
import { StorageError, type Storage } from "../storage.js";
import { fileRoutes } from "./files.js";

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

/**
 * Archivierte Projekte tragen den Status „abgeschlossen“, ihr Ordner liegt dann unter „Archiv“.
 * Sie lassen sich ansehen, aber nicht mehr ändern.
 */
export const ARCHIVED = "abgeschlossen";

interface ProjectRow {
  id: string;
  name: string;
  customerName: string;
  status: string;
  allMembers: boolean;
  folder: string | null;
  createdBy: string | null;
  memberIds: string[];
}

/** Archivieren und wiederherstellen darf nur, wer das Projekt angelegt hat, und jeder Admin. */
const mayArchive = (user: AppUser, p: { createdBy: string | null }) => user.role === "admin" || p.createdBy === user.id;

const forUser = <T extends ProjectRow>(user: AppUser, p: T) => ({
  ...p,
  archived: p.status === ARCHIVED,
  canArchive: mayArchive(user, p),
});

const ARCHIVED_ERROR = { error: "Das Projekt ist archiviert und kann nur angesehen werden." };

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
  news: News;
}

export function projectRoutes(app: FastifyInstance, db: Db, opts: ProjectRouteOptions) {
  const { storage, folders } = opts;
  async function load(user: AppUser, id: string) {
    const r = await db.query(
      `SELECT ${columns} FROM projects p JOIN customers c ON c.id = p.customer_id
       WHERE p.id = $1 AND ${visibleWhere(user, "$2")}`,
      [id, user.id],
    );
    const p = r.rows[0] as ProjectRow | undefined;
    return p && forUser(user, p);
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

  /** Aktive Projekte; mit ?archiv=1 auch die archivierten (`archived`), z. B. für die Suche in der App */
  app.get<{ Querystring: { archiv?: string } }>("/projects", async (req) => {
    const r = await db.query(
      `SELECT ${columns} FROM projects p JOIN customers c ON c.id = p.customer_id
       WHERE ${visibleWhere(req.user, "$1")} AND ($2 OR p.status <> '${ARCHIVED}') ORDER BY p.created_at DESC`,
      [req.user.id, req.query.archiv === "1"],
    );
    return (r.rows as ProjectRow[]).map((p) => forUser(req.user, p));
  });

  app.get<{ Params: { id: string } }>("/projects/:id", async (req, reply) => {
    const p = await load(req.user, req.params.id);
    return p ?? reply.code(404).send({ error: "Projekt nicht gefunden" });
  });

  const createBody = z.object({
    id: requestId,
    customerId: z.string().uuid(),
    name: z.string().trim().min(1).max(200),
    description: z.string().max(5000).nullish(),
    allMembers: z.boolean().default(false),
    memberIds: z.array(z.string().uuid()).default([]),
    contacts: z.array(contactBody).max(50).default([]),
  });

  app.post("/projects", { preHandler: requireRight(managesProjects) }, async (req, reply) => {
    const { id: sentId, ...b } = createBody.parse(req.body);
    refuseChanged(sentId, b);
    const sent = structuredClone(b);
    /** Beim ersten Versuch schon angelegt, nur die Antwort kam nicht an */
    const savedBefore = async () => {
      const saved = sentId && (await db.query("SELECT created_by FROM projects WHERE id = $1", [sentId])).rows[0];
      if (saved && saved.created_by !== req.user.id) throw takenId();
      return saved ? load(req.user, sentId!) : undefined;
    };
    const before = await savedBefore();
    if (before) return reply.code(201).send(before);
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
        `INSERT INTO projects (id, customer_id, name, description, all_members, folder, created_by)
         VALUES (COALESCE($7, gen_random_uuid()), $1, $2, $3, $4, $5, $6) ON CONFLICT (id) DO NOTHING RETURNING id`,
        [b.customerId, b.name, b.description ?? null, b.allMembers, folder, req.user.id, sentId ?? null],
      );
      if (!p.rowCount) return null;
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
    // Der erste Versuch lief noch, als der zweite ankam
    if (!projectId) return reply.code(201).send(await savedBefore());
    rememberSaved(sentId, sent);
    const project = await load(req.user, projectId);
    if (project) opts.news.project(project, project.memberIds, project.allMembers, req.user.id);
    return reply.code(201).send(project);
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
    const now = await load(req.user, p.id);
    // nur wer neu dazugekommen ist
    if (now) {
      opts.news.project(now, now.memberIds.filter((id) => !p.memberIds.includes(id) && !p.allMembers), now.allMembers && !p.allMembers, req.user.id);
    }
    return now;
  });

  /** Beteiligte (Architekt, Handwerker) des Projekts ersetzen. */
  app.put<{ Params: { id: string } }>("/projects/:id/contacts", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    if (p.archived) return reply.code(409).send(ARCHIVED_ERROR);
    const contacts = z.array(contactBody).max(50).parse(req.body);
    await tx(db, async (c) => {
      await c.query("DELETE FROM project_contacts WHERE project_id = $1", [p.id]);
      await insertContacts(c, p.id, contacts);
    });
    return load(req.user, p.id);
  });

  // ---------- Archiv ----------

  /** Ordner verschieben und Status setzen. Klappt das Speichern nicht, kommt der Ordner zurück an seinen Platz. */
  async function setArchived(req: FastifyRequest<{ Params: { id: string } }>, reply: FastifyReply, archive: boolean) {
    const p = await load(req.user, req.params.id);
    if (!p) return reply.code(404).send({ error: "Projekt nicht gefunden" });
    if (!p.canArchive) {
      return reply.code(403).send({ error: "Nur wer das Projekt angelegt hat oder ein Admin darf das." });
    }
    let moved: { from: string; to: string } | undefined;
    try {
      await tx(db, async (c) => {
        const now = (await c.query("SELECT status, folder FROM projects WHERE id = $1 FOR UPDATE", [p.id])).rows[0] as
          | { status: string; folder: string | null }
          | undefined;
        if (!now || (now.status === ARCHIVED) === archive) return;
        let folder = now.folder;
        if (folder) {
          folder = await (archive ? storage.archiveProjectFolder(folder) : storage.restoreProjectFolder(folder));
          moved = { from: now.folder!, to: folder };
        }
        await c.query("UPDATE projects SET status = $2, folder = $3 WHERE id = $1", [p.id, archive ? ARCHIVED : "aktiv", folder]);
        // Zugeordnete Mappen aus ProMap sind damit auch abgeschlossen: Häkchen „In der Jokesch-App zeigen“ aus
        if (archive) await c.query("DELETE FROM promap_shown WHERE project_id = $1", [p.id]);
      });
    } catch (e) {
      if (moved) await storage.moveProjectFolder(moved.to, moved.from).catch((err) => req.log.error(err));
      throw e;
    }
    return load(req.user, p.id);
  }

  app.post<{ Params: { id: string } }>("/projects/:id/archive", (req, reply) => setArchived(req, reply, true));
  app.post<{ Params: { id: string } }>("/projects/:id/restore", (req, reply) => setArchived(req, reply, false));

  // ---------- Dateien ----------

  async function projectFolder(req: FastifyRequest, reply: FastifyReply) {
    const p = await load(req.user, (req.params as { id: string }).id);
    if (!p) {
      reply.code(404).send({ error: "Projekt nicht gefunden" });
      return undefined;
    }
    if (!p.folder) {
      reply.code(409).send({ error: "Projekt hat keinen Ordner" });
      return undefined;
    }
    if (p.archived && req.method !== "GET" && req.method !== "HEAD") {
      reply.code(409).send(ARCHIVED_ERROR);
      return undefined;
    }
    return p.folder;
  }

  fileRoutes(app, db, "/projects/:id", storage, opts.maxUploadBytes, projectFolder);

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
    if (p.archived) return reply.code(409).send(ARCHIVED_ERROR);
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
