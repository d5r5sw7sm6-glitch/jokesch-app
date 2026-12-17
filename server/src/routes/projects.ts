import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { requireRole, type AppUser } from "../auth.js";
import { tx, type Db } from "../db.js";
import { SpaceRole, type OpenCloud } from "../opencloud.js";

const columns = `p.id, p.customer_id AS "customerId", c.name AS "customerName", p.name, p.description,
  p.status, p.all_members AS "allMembers", p.opencloud_drive_id AS "opencloudDriveId",
  p.opencloud_web_url AS "opencloudWebUrl", p.created_by AS "createdBy", p.created_at AS "createdAt",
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
function visibleWhere(user: AppUser, param: string) {
  return user.role === "admin"
    ? `(${param}::uuid IS NOT NULL)`
    : `(p.all_members OR p.created_by = ${param}
        OR EXISTS (SELECT 1 FROM project_members m WHERE m.project_id = p.id AND m.user_id = ${param}))`;
}

export function projectRoutes(app: FastifyInstance, db: Db, oc: OpenCloud, folders: string[]) {
  async function load(user: AppUser, id: string) {
    const r = await db.query(
      `SELECT ${columns} FROM projects p JOIN customers c ON c.id = p.customer_id
       WHERE p.id = $1 AND ${visibleWhere(user, "$2")}`,
      [id, user.id],
    );
    return r.rows[0] as
      | { id: string; name: string; allMembers: boolean; opencloudDriveId: string | null; createdBy: string; memberIds: string[] }
      | undefined;
  }

  /** Admins dürfen alles, Projektleiter nur Projekte, die sie sehen. */
  async function loadManaged(req: FastifyRequest<{ Params: { id: string } }>, reply: FastifyReply) {
    if (req.user.role === "mitarbeiter") {
      reply.code(403).send({ error: "Keine Berechtigung" });
      return undefined;
    }
    const p = await load(req.user, req.params.id);
    if (!p) reply.code(404).send({ error: "Projekt nicht gefunden" });
    return p;
  }

  /**
   * Gleicht die Mitglieder des OpenCloud-Spaces mit dem Projekt ab:
   * fehlende Mitglieder werden als Bearbeiter eingeladen, entfernte verlieren den Zugriff.
   * Manager-Rechte (z. B. der Ersteller) bleiben unangetastet.
   */
  async function syncSpace(token: string, projectId: string) {
    const r = await db.query(
      `SELECT p.opencloud_drive_id AS drive, u.opencloud_id AS oc
       FROM projects p
       LEFT JOIN users u ON u.active AND (p.all_members OR u.id IN
         (SELECT user_id FROM project_members WHERE project_id = p.id))
       WHERE p.id = $1`,
      [projectId],
    );
    const drive: string | null = r.rows[0]?.drive ?? null;
    if (!drive) return;
    const wanted = new Set(r.rows.map((x) => x.oc).filter(Boolean) as string[]);
    const perms = await oc.listSpacePermissions(token, drive);
    const has = new Set(perms.map((p) => p.userId));
    await oc.inviteToSpace(token, drive, [...wanted].filter((id) => !has.has(id)), SpaceRole.editor);
    for (const p of perms) {
      if (p.userId && !wanted.has(p.userId) && !p.roles.includes(SpaceRole.manager)) {
        await oc.removeSpacePermission(token, drive, p.id);
      }
    }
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

  app.post("/projects", { preHandler: requireRole("admin", "projektleiter") }, async (req, reply) => {
    const b = createBody.parse(req.body);
    // Mitglieder legt nur der Admin fest; bei Projektleitern ist zunächst nur der Ersteller Mitglied
    if (req.user.role !== "admin") {
      b.allMembers = false;
      b.memberIds = [];
    }
    const customer = (await db.query("SELECT name FROM customers WHERE id = $1", [b.customerId])).rows[0];
    if (!customer) return reply.code(400).send({ error: "Kunde nicht gefunden" });

    // 1. Space in OpenCloud anlegen (der Ersteller wird dort automatisch Manager)
    const space = await oc.createProjectSpace(req.token, `${customer.name} – ${b.name}`, b.description ?? undefined);

    // 2. Projekt, Mitglieder und Projekt-Chat speichern
    const projectId = await tx(db, async (c) => {
      const p = await c.query(
        `INSERT INTO projects (customer_id, name, description, all_members, opencloud_drive_id, opencloud_web_url, created_by)
         VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
        [b.customerId, b.name, b.description ?? null, b.allMembers, space.id, space.webUrl, req.user.id],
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

    // 3. Ordnerstruktur und Freigaben in OpenCloud. Fehler hier lassen das Projekt bestehen.
    let syncError: string | undefined;
    try {
      for (const f of folders) await oc.createFolder(req.token, space.id, f);
      await syncSpace(req.token, projectId);
    } catch (e) {
      syncError = (e as Error).message;
      req.log.error({ err: e, projectId }, "OpenCloud-Abgleich fehlgeschlagen");
    }
    return reply.code(201).send({ ...(await load(req.user, projectId)), ...(syncError ? { syncError } : {}) });
  });

  const membersBody = z.object({
    allMembers: z.boolean(),
    memberIds: z.array(z.string().uuid()),
  });

  /** Mitglieder festlegen: nur Admins. */
  app.put<{ Params: { id: string } }>("/projects/:id/members", { preHandler: requireRole("admin") }, async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    const b = membersBody.parse(req.body);
    await tx(db, async (c) => {
      await c.query("UPDATE projects SET all_members = $2 WHERE id = $1", [p.id, b.allMembers]);
      await c.query("DELETE FROM project_members WHERE project_id = $1", [p.id]);
      await c.query(
        `INSERT INTO project_members (project_id, user_id) SELECT $1, u.id FROM users u WHERE u.id = ANY($2::uuid[])`,
        [p.id, [...new Set([...b.memberIds, p.createdBy])]],
      );
    });
    let syncError: string | undefined;
    try {
      await syncSpace(req.token, p.id);
    } catch (e) {
      syncError = (e as Error).message;
      req.log.error({ err: e, projectId: p.id }, "OpenCloud-Abgleich fehlgeschlagen");
    }
    return { ...(await load(req.user, p.id)), ...(syncError ? { syncError } : {}) };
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

  const shareBody = z.object({
    folder: z.string().min(1).default("Kunde"),
    password: z.string().min(8),
    expiresAt: z.string().datetime().optional(),
  });

  /** Kunden-Freigabe: Link mit Passwort auf einen Ordner des Projekts. */
  app.post<{ Params: { id: string } }>("/projects/:id/shares", async (req, reply) => {
    const p = await loadManaged(req, reply);
    if (!p) return;
    if (!p.opencloudDriveId) return reply.code(409).send({ error: "Projekt hat keinen OpenCloud-Ordner" });
    const b = shareBody.parse(req.body);
    const link = await oc.createFolderLink(req.token, p.opencloudDriveId, b.folder, {
      password: b.password,
      expiresAt: b.expiresAt,
      displayName: `Kunde – ${p.name}`,
    });
    return reply.code(201).send(link);
  });
}
