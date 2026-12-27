import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import type { Readable } from "node:stream";
import { z } from "zod";
import type { AppUser } from "../auth.js";
import { tx, type Db } from "../db.js";
import type { News } from "../news.js";
import { refuseChanged, rememberSaved, requestId, takenId } from "../repeats.js";
import { contentType, disposition, isImage, safeName, StorageError } from "../storage.js";
import { onlyRawBody } from "../upload.js";
import { visibleWhere } from "./projects.js";

/** So viele Nachrichten liefert ein Chat höchstens (die neuesten). */
const MESSAGE_LIMIT = 300;
/** Anhänge liegen in der Datenbank und werden am Stück geladen, deshalb kleiner als Projektdateien. */
const MAX_ATTACHMENT_MB = 50;

const messageColumns = `m.id, m.chat_id AS "chatId", m.user_id AS "userId", u.display_name AS "userName", m.body,
  m.created_at AS "createdAt",
  CASE WHEN m.latitude IS NULL THEN NULL
       ELSE json_build_object('latitude', m.latitude, 'longitude', m.longitude, 'address', m.address) END AS "location",
  COALESCE((SELECT json_agg(json_build_object('id', a.id, 'kind', a.kind, 'fileName', a.file_name, 'size', a.size)
      ORDER BY a.created_at) FROM chat_attachments a WHERE a.message_id = m.id), '[]') AS "attachments",
  COALESCE((SELECT json_object_agg(x.emoji, x.names) FROM (
      SELECT r.emoji, json_agg(ru.display_name ORDER BY ru.display_name) AS names
      FROM message_reactions r JOIN users ru ON ru.id = r.user_id
      WHERE r.message_id = m.id GROUP BY r.emoji) x), '{}') AS "reactions"`;

/** Vorschau der letzten Nachricht in der Chatliste */
const previewSql = `CASE WHEN lm.body <> '' THEN lm.body
  WHEN lm.latitude IS NOT NULL THEN '📍 Standort'
  WHEN (SELECT a.kind FROM chat_attachments a WHERE a.message_id = lm.id ORDER BY a.created_at LIMIT 1) = 'image' THEN '📷 Foto'
  WHEN lm.id IS NOT NULL THEN '📎 Datei' END`;

/** Chats, die der Mitarbeiter sehen darf: Firmen-Chat für alle, Projekt-Chats wie die Projekte. */
export function chatQuery(user: AppUser, where: string) {
  return `SELECT c.id,
      CASE WHEN c.kind = 'global' THEN 'Firmen-Chat' ELSE cu.name || ' – ' || p.name END AS title,
      c.project_id AS "projectId",
      ${previewSql} AS "lastMessage",
      lm.created_at AS "lastDate",
      EXISTS (SELECT 1 FROM project_members pm WHERE pm.project_id = c.project_id AND pm.user_id = $1) AS "personal",
      (SELECT count(*)::int FROM messages x
        WHERE x.chat_id = c.id AND x.user_id <> $1
          AND x.created_at > COALESCE(r.last_read_at, (SELECT created_at FROM users WHERE id = $1))) AS "unreadCount"
    FROM chats c
    LEFT JOIN projects p ON p.id = c.project_id
    LEFT JOIN customers cu ON cu.id = p.customer_id
    LEFT JOIN chat_reads r ON r.chat_id = c.id AND r.user_id = $1
    LEFT JOIN LATERAL (SELECT * FROM messages m WHERE m.chat_id = c.id ORDER BY m.created_at DESC LIMIT 1) lm ON true
    WHERE (c.kind = 'global' OR ${visibleWhere(user, "$1")}) AND ${where}`;
}

export interface ChatRouteOptions {
  maxUploadBytes: number;
  news: News;
}

export function chatRoutes(app: FastifyInstance, db: Db, opts: ChatRouteOptions) {
  const maxAttachmentBytes = Math.min(opts.maxUploadBytes, MAX_ATTACHMENT_MB * 1024 * 1024);
  const maxAttachmentMb = Math.round(maxAttachmentBytes / 1024 / 1024);
  type ChatReq = FastifyRequest<{ Params: { id: string } }>;

  async function loadChat(req: ChatReq, reply: FastifyReply) {
    const r = await db.query(chatQuery(req.user, "c.id = $2"), [req.user.id, req.params.id]);
    if (!r.rows[0]) reply.code(404).send({ error: "Chat nicht gefunden" });
    return r.rows[0] as { id: string } | undefined;
  }

  async function loadMessage(chatId: string, messageId: string) {
    const r = await db.query(
      `SELECT ${messageColumns} FROM messages m JOIN users u ON u.id = m.user_id WHERE m.id = $1 AND m.chat_id = $2`,
      [messageId, chatId],
    );
    return r.rows[0];
  }

  /** Alle sichtbaren Chats mit letzter Nachricht und Anzahl ungelesener Nachrichten. */
  app.get("/chats", async (req) => {
    const r = await db.query(
      `${chatQuery(req.user, "true")} ORDER BY (c.kind = 'global') DESC, lm.created_at DESC NULLS LAST`,
      [req.user.id],
    );
    return r.rows;
  });

  /** Der Chat eines Projekts */
  app.get<{ Params: { id: string } }>("/projects/:id/chat", async (req, reply) => {
    const r = await db.query(chatQuery(req.user, "c.project_id = $2"), [req.user.id, req.params.id]);
    return r.rows[0] ?? reply.code(404).send({ error: "Chat nicht gefunden" });
  });

  /** Die neuesten Nachrichten eines Chats, älteste zuerst. */
  app.get<{ Params: { id: string } }>("/chats/:id/messages", async (req, reply) => {
    const chat = await loadChat(req, reply);
    if (!chat) return;
    const r = await db.query(
      `SELECT * FROM (SELECT ${messageColumns} FROM messages m JOIN users u ON u.id = m.user_id
         WHERE m.chat_id = $1 ORDER BY m.created_at DESC LIMIT ${MESSAGE_LIMIT}) x ORDER BY x."createdAt"`,
      [chat.id],
    );
    return r.rows;
  });

  const messageBody = z.object({
    id: requestId,
    body: z.string().max(10_000).default(""),
    attachmentIds: z.array(z.string().uuid()).max(20).default([]),
    location: z.object({
      latitude: z.number().min(-90).max(90),
      longitude: z.number().min(-180).max(180),
      address: z.string().max(500).nullish(),
    }).nullish(),
  });

  /** Nachricht senden: Text, vorher hochgeladene Anhänge und/oder Standort. */
  app.post<{ Params: { id: string } }>("/chats/:id/messages", async (req, reply) => {
    const chat = await loadChat(req, reply);
    if (!chat) return;
    const b = messageBody.parse(req.body ?? {});
    const body = b.body.trim();
    if (!body && !b.attachmentIds.length && !b.location) {
      return reply.code(400).send({ error: "Die Nachricht ist leer" });
    }
    // Ohne die Anhänge: Beim zweiten Versuch lädt die App sie neu hoch, sie haben dann andere Kennungen
    const content = { body, location: b.location };
    refuseChanged(b.id, content);
    const id = await tx(db, async (c) => {
      const m = await c.query(
        `INSERT INTO messages (id, chat_id, user_id, body, latitude, longitude, address)
         VALUES (COALESCE($7, gen_random_uuid()), $1, $2, $3, $4, $5, $6) ON CONFLICT (id) DO NOTHING RETURNING id`,
        [chat.id, req.user.id, body, b.location?.latitude ?? null, b.location?.longitude ?? null, b.location?.address ?? null, b.id ?? null],
      );
      if (!m.rowCount) return null;
      const messageId: string = m.rows[0].id;
      if (b.attachmentIds.length) {
        // nur eigene, noch nicht verwendete Anhänge dieses Chats
        const a = await c.query(
          `UPDATE chat_attachments SET message_id = $1
           WHERE id = ANY($2::uuid[]) AND chat_id = $3 AND user_id = $4 AND message_id IS NULL`,
          [messageId, b.attachmentIds, chat.id, req.user.id],
        );
        if (a.rowCount !== new Set(b.attachmentIds).size) throw new StorageError("Anhang nicht gefunden");
      }
      return messageId;
    });
    if (!id) {
      // Beim ersten Versuch schon gespeichert, nur die Antwort kam nicht an
      const saved = await loadMessage(chat.id, b.id!);
      if (saved?.userId !== req.user.id) throw takenId();
      return reply.code(201).send(saved);
    }
    rememberSaved(b.id, content);
    // Erst nach der Transaktion: Sonst belegt jede Nachricht zwei Verbindungen, und viele gleichzeitig blockieren sich.
    // Die eigene Nachricht gilt als gelesen.
    await markRead(chat.id, req.user.id);
    const sent = await loadMessage(chat.id, id);
    opts.news.chatMessage(chat.id, req.user, body || (b.location ? "📍 Standort" : sent.attachments[0]?.kind === "image" ? "📷 Foto" : "📎 Datei"));
    return reply.code(201).send(sent);
  });

  /** Anhang hochladen (Rohdaten als application/octet-stream), ?name=Foto.jpg – danach mit der Nachricht senden (höchstens 50 MB). */
  app.post<{ Params: { id: string }; Querystring: { name?: string } }>(
    "/chats/:id/attachments",
    { bodyLimit: opts.maxUploadBytes, onRequest: onlyRawBody },
    async (req, reply) => {
      const chat = await loadChat(req, reply);
      if (!chat) return;
      const stream = req.body as Readable | undefined;
      if (!stream || typeof stream.pipe !== "function") {
        return reply.code(415).send({ error: "Bitte als application/octet-stream senden" });
      }
      const tooBig = () => reply.code(413)
        .send({ error: `Im Chat gehen Dateien bis ${maxAttachmentMb} MB. Größere bitte ins Projekt hochladen.` });
      if (Number(req.headers["content-length"] ?? 0) > maxAttachmentBytes) return tooBig();
      const name = safeName(req.query.name ?? "Datei");
      const chunks: Buffer[] = [];
      let size = 0;
      for await (const chunk of stream) {
        size += (chunk as Buffer).length;
        if (size > maxAttachmentBytes) {
          stream.destroy();
          return tooBig();
        }
        chunks.push(chunk as Buffer);
      }
      if (!size) return reply.code(400).send({ error: "Datei ist leer" });
      const r = await db.query(
        `INSERT INTO chat_attachments (chat_id, user_id, kind, file_name, size, data)
         VALUES ($1, $2, $3, $4, $5, $6) RETURNING id, kind, file_name AS "fileName", size`,
        [chat.id, req.user.id, isImage(name) ? "image" : "file", name, size, Buffer.concat(chunks)],
      );
      // Hochgeladene, aber nie gesendete Anhänge nach einem Tag aufräumen
      await db.query(`DELETE FROM chat_attachments WHERE message_id IS NULL AND created_at < now() - interval '1 day'`);
      return reply.code(201).send(r.rows[0]);
    },
  );

  /** Anhang herunterladen bzw. anzeigen */
  app.get<{ Params: { id: string; attachmentId: string } }>("/chats/:id/attachments/:attachmentId", async (req, reply) => {
    const chat = await loadChat(req, reply);
    if (!chat) return;
    const r = await db.query(
      `SELECT file_name, data FROM chat_attachments
       WHERE id = $1 AND chat_id = $2 AND (message_id IS NOT NULL OR user_id = $3)`,
      [req.params.attachmentId, chat.id, req.user.id],
    );
    const a = r.rows[0] as { file_name: string; data: Buffer } | undefined;
    if (!a) return reply.code(404).send({ error: "Anhang nicht gefunden" });
    return reply
      .header("content-type", contentType(a.file_name))
      .header("content-disposition", disposition(a.file_name, isImage(a.file_name)))
      .header("cache-control", "private, max-age=31536000, immutable")
      .send(a.data);
  });

  /** Emoji-Reaktion an- oder abschalten */
  app.post<{ Params: { id: string; messageId: string } }>("/chats/:id/messages/:messageId/reactions", async (req, reply) => {
    const chat = await loadChat(req, reply);
    if (!chat) return;
    const { emoji } = z.object({ emoji: z.string().trim().min(1).max(16) }).parse(req.body);
    if (!(await loadMessage(chat.id, req.params.messageId))) return reply.code(404).send({ error: "Nachricht nicht gefunden" });
    const removed = await db.query(
      "DELETE FROM message_reactions WHERE message_id = $1 AND user_id = $2 AND emoji = $3",
      [req.params.messageId, req.user.id, emoji],
    );
    if (!removed.rowCount) {
      await db.query("INSERT INTO message_reactions (message_id, user_id, emoji) VALUES ($1, $2, $3)",
        [req.params.messageId, req.user.id, emoji]);
    }
    return loadMessage(chat.id, req.params.messageId);
  });

  async function markRead(chatId: string, userId: string) {
    await db.query(
      `INSERT INTO chat_reads (chat_id, user_id, last_read_at) VALUES ($1, $2, now())
       ON CONFLICT (chat_id, user_id) DO UPDATE SET last_read_at = now()`,
      [chatId, userId],
    );
  }

  /** Chat als gelesen markieren */
  app.post<{ Params: { id: string } }>("/chats/:id/read", async (req, reply) => {
    const chat = await loadChat(req, reply);
    if (!chat) return;
    await markRead(chat.id, req.user.id);
    opts.news.refresh([req.user.id]);
    return { ok: true };
  });
}
