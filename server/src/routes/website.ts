import { Readable } from "node:stream";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { TIME_ZONE } from "../calendar.js";
import { esc } from "../html.js";
import type { Mail, Mailer } from "../mail.js";
import { DATA_FOLDER, safeName, type Storage } from "../storage.js";
import { hourlyLimit } from "../throttle.js";

/** Pläne von der Website liegen unter „Daten“, damit sie auch in der App zu sehen sind. */
export const WEBSITE_FOLDER = "Website-Anfragen";

const MB = 1024 * 1024;
const MAX_PLAN = 20 * MB;
/** Größere Anhänge lehnen viele Postfächer ab; der Plan liegt dann nur im Ordner. */
const MAX_ATTACHMENT = 10 * MB;
/** Audioplaner und Bedarfsanalyse: je Datei und alle zusammen */
const MAX_FILE = 25 * MB;
const MAX_FILES_TOTAL = 40 * MB;
const MAX_FILES = 5;
/** Dateien kommen als Base64, das braucht ein Drittel mehr Platz. */
const BODY_LIMIT = Math.ceil((MAX_PLAN + 5 * MB) * 1.4);
export const REQUEST_BODY_LIMIT = Math.ceil((MAX_FILES_TOTAL + 5 * MB) * 1.4);
const PER_ADDRESS = 5;
const PER_HOUR = 40;
const MAX_PARALLEL = 3;

const line = (max: number) => z.string().trim().max(max).transform((s) => s.replace(/[\u0000-\u001f]+/g, " "));
const input = z.object({
  name: line(120).pipe(z.string().min(1, "Bitte den Namen angeben")),
  kontakt: line(200).pipe(z.string().min(3, "Bitte E-Mail oder Telefon angeben")),
  buero: line(120).default(""),
  projekt: z.string().trim().max(5000).default(""),
  /** Position in Prozent, gemessen von links oben */
  markierungen: z.array(z.object({
    art: z.enum(["Musik", "Bild", "WLAN", "Steuerung"]),
    x: z.number().min(0).max(100),
    y: z.number().min(0).max(100),
  })).max(100).default([]),
  plan: z.string().min(1, "Bitte einen Plan auswählen"),
  /** Vom Browser gezeichnet: der Plan mit den Markierungen */
  planMarkiert: z.string().optional(),
  /** Für Menschen unsichtbar; ausgefüllt = Spam */
  webseite: z.string().max(500).default(""),
});

/** Base64-Dateien aus einem Formular, höchstens `MAX_FILES` */
export const filesInput = z.array(z.object({ name: line(255), inhalt: z.string().min(1) })).max(MAX_FILES, `Bitte höchstens ${MAX_FILES} Dateien senden`).default([]);

const text = (max: number) => z.string().trim().max(max);
const requestInput = z.object({
  /** Überschrift des Formulars, z. B. „Audioplaner“ */
  formular: line(60).pipe(z.string().min(1, "Formular fehlt")),
  name: line(120).pipe(z.string().min(1, "Bitte den Namen angeben")),
  email: line(200).pipe(z.union([z.literal(""), z.email("Bitte eine gültige E-Mail-Adresse angeben")])).default(""),
  telefon: line(60).default(""),
  firma: line(120).default(""),
  abschnitte: z.array(z.object({
    titel: line(120),
    antworten: z.array(z.object({ frage: line(500), antwort: text(5000), anmerkung: text(5000).default("") })).max(60),
  })).min(1).max(20),
  /** Vom Browser erstellte Übersicht aller Antworten */
  pdf: z.string().optional(),
  dateien: filesInput,
  /** Für Menschen unsichtbar; ausgefüllt = Spam */
  webseite: z.string().max(500).default(""),
}).refine((d) => d.email || d.telefon, "Bitte E-Mail oder Telefon angeben");

/** Erkennt den Dateityp am Inhalt, nicht am mitgeschickten Namen. */
function kindOf(b: Buffer): { ext: string; contentType: string } | undefined {
  if (b.subarray(0, 5).toString("latin1") === "%PDF-") return { ext: ".pdf", contentType: "application/pdf" };
  if (b.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff]))) return { ext: ".jpg", contentType: "image/jpeg" };
  if (b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return { ext: ".png", contentType: "image/png" };
  if (b.subarray(0, 4).toString("latin1") === "RIFF" && b.subarray(8, 12).toString("latin1") === "WEBP") return { ext: ".webp", contentType: "image/webp" };
  if (b.subarray(0, 4).equals(Buffer.from([0x50, 0x4b, 0x03, 0x04]))) return { ext: ".zip", contentType: "application/zip" };
  return undefined;
}

/** Name für eine hochgeladene Datei; die Endung richtet sich nach dem Inhalt. */
function fileName(name: string, ext: string): string {
  const stem = name.replace(/\.[^.]*$/, "").replace(/^[\s.~$]+/, "").slice(0, 80);
  return safeName(`${/[\p{L}\p{N}]/u.test(stem) ? stem : "Datei"}${ext}`);
}

/** „2026-12-26 11.41“ (deutsche Zeit) */
const stamp = () => new Intl.DateTimeFormat("sv-SE", { timeZone: TIME_ZONE, dateStyle: "short", timeStyle: "short" })
  .format(new Date()).replace(":", ".");

export type Attachments = NonNullable<Mail["attachments"]>;
export class FileError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

/** Prüft Art und Größe; was nicht geht, meldet ein FileError */
export function readFiles(list: z.infer<typeof filesInput>): Attachments {
  let total = 0;
  return list.map(({ name, inhalt }) => {
    const content = Buffer.from(inhalt, "base64");
    const kind = kindOf(content);
    if (!kind) throw new FileError(415, `„${name}“ geht hier leider nicht. Bitte PDF, JPG, PNG, WebP oder ZIP senden`);
    if (content.length > MAX_FILE) throw new FileError(413, `„${name}“ ist größer als 25 MB`);
    if ((total += content.length) > MAX_FILES_TOTAL) throw new FileError(413, "Die Dateien sind zusammen größer als 40 MB");
    return { filename: fileName(name, kind.ext), content, contentType: kind.contentType };
  });
}

/** Neuer Ordner unter „Website-Anfragen“ */
export const requestFolder = (name: string) => `${WEBSITE_FOLDER}/${safeName(`${stamp()} ${name}`)}`;

export async function saveFiles(storage: Storage, folder: string, files: Attachments) {
  for (const f of files) await storage.save(DATA_FOLDER, `${folder}/${f.filename}`, Readable.from([f.content]), REQUEST_BODY_LIMIT);
}

/** Was zusammen noch in eine E-Mail passt */
export function fitting(files: Attachments): Attachments {
  let size = 0;
  return files.filter((f) => size + f.content.length <= MAX_ATTACHMENT && (size += f.content.length));
}

/** Überschrift mit Zeilen darunter */
interface Block { title?: string; rows: [string, string][] }

/** Anfragen von der Website (Plan der Architektenseite, Audioplaner, Bedarfsanalyse): öffentlich, deshalb eng begrenzt. */
export function websiteRoutes(app: FastifyInstance, o: {
  storage: Storage;
  mailer: Mailer | null;
  /** Empfänger der Pläne; leer = Funktion aus */
  mailTo: string | undefined;
  /** Adressen der Website, die senden dürfen */
  origins: string[];
}) {
  /** Zählt vor dem Lesen des Inhalts, damit niemand den Server mit großen Anfragen aufhält. */
  const take = hourlyLimit(PER_ADDRESS, PER_HOUR);
  let running = 0;

  function allowOrigin(req: FastifyRequest, reply: FastifyReply): boolean {
    reply.header("vary", "Origin");
    const origin = req.headers.origin;
    if (!o.mailTo || !origin || !o.origins.includes(origin)) return false;
    reply.header("access-control-allow-origin", origin);
    return true;
  }

  const route = (url: string, bodyLimit: number, handler: (req: FastifyRequest, reply: FastifyReply) => Promise<unknown>) => {
    app.options(url, async (req, reply) => {
      if (!allowOrigin(req, reply)) return reply.code(403).send();
      return reply.header("access-control-allow-methods", "POST").header("access-control-allow-headers", "content-type")
        .header("access-control-max-age", "86400").code(204).send();
    });
    app.post(url, {
      bodyLimit,
      onRequest: async (req, reply) => {
        if (!allowOrigin(req, reply)) return reply.code(403).send({ error: "Nicht erlaubt" });
        if (running >= MAX_PARALLEL) return reply.code(503).send({ error: "Gerade kommen viele Anfragen an. Bitte gleich noch einmal versuchen." });
        if (!take(req.ip)) return reply.code(429).send({ error: "Zu viele Anfragen. Bitte später noch einmal versuchen oder anrufen." });
        running++;
        reply.raw.once("close", () => { running--; });
      },
    }, handler);
  };

  /**
   * Legt die Anfrage im Ordner ab und meldet sie per E-Mail. Danach ist sie gespeichert: Ein Fehler beim Mailversand
   * soll den Absender nicht zum zweiten Versuch auffordern.
   */
  async function deliver(req: FastifyRequest, a: { folderName: string; subject: string; title: string; replyTo: string; blocks: Block[]; files: Attachments }) {
    const facts = `${blocksAsText(a.blocks)}\n`.replace(/\r?\n/g, "\r\n");
    const folder = requestFolder(a.folderName);
    await saveFiles(o.storage, folder, [...a.files, { filename: "Angaben.txt", content: Buffer.from(facts), contentType: "text/plain" }]);
    if (!o.mailer) return req.log.error(`Anfrage gespeichert, aber kein Postfach eingerichtet: ${folder}`);
    await o.mailer.send(websiteMail({ ...a, to: o.mailTo!, folder: `${DATA_FOLDER}/${folder}` }))
      .catch((e) => req.log.error(`Anfrage gespeichert, E-Mail nicht verschickt: ${(e as Error).message}`));
  }

  route("/website/plan", BODY_LIMIT, async (req, reply) => {
    const d = input.parse(req.body);
    if (d.webseite) return reply.code(201).send({ ok: true });

    const plan = Buffer.from(d.plan, "base64");
    const kind = kindOf(plan);
    if (!kind) return reply.code(415).send({ error: "Bitte PDF, JPG oder PNG senden" });
    if (plan.length > MAX_PLAN) return reply.code(413).send({ error: "Der Plan ist größer als 20 MB" });
    const marked = d.planMarkiert ? Buffer.from(d.planMarkiert, "base64") : undefined;
    const markedOk = marked && kindOf(marked)?.ext === ".jpg";

    const files = [
      { filename: `Plan${kind.ext}`, content: plan, contentType: kind.contentType },
      ...(markedOk ? [{ filename: "Plan mit Markierungen.jpg", content: marked, contentType: "image/jpeg" }] : []),
    ];
    const count = new Map<string, number>();
    for (const m of d.markierungen) count.set(m.art, (count.get(m.art) ?? 0) + 1);
    const facts: [string, string][] = [
      ["Name", d.name],
      ...(d.buero ? [["Büro", d.buero] as [string, string]] : []),
      ["Kontakt", d.kontakt],
      ...(d.projekt ? [["Projekt und Wünsche", d.projekt] as [string, string]] : []),
      ...(count.size ? [["Markiert", [...count].map(([art, n]) => `${n} × ${art}`).join(", ")] as [string, string]] : []),
    ];

    await deliver(req, {
      folderName: (d.buero || d.name).slice(0, 80),
      subject: `Neuer Plan von ${d.buero || d.name}`,
      title: "Neuer Plan über die Website",
      replyTo: d.kontakt,
      blocks: [{ rows: facts }],
      files,
    });
    return reply.code(201).send({ ok: true });
  });

  // Audioplaner und Bedarfsanalyse: Die Fragen stehen auf der Website und lassen sich dort ändern
  route("/website/anfrage", REQUEST_BODY_LIMIT, async (req, reply) => {
    const d = requestInput.parse(req.body);
    if (d.webseite) return reply.code(201).send({ ok: true });

    const files: Attachments = [];
    const pdf = d.pdf ? Buffer.from(d.pdf, "base64") : undefined;
    if (pdf && kindOf(pdf)?.ext === ".pdf") files.push({ filename: fileName(d.formular, ".pdf"), content: pdf, contentType: "application/pdf" });
    try {
      files.push(...readFiles(d.dateien));
    } catch (e) {
      if (e instanceof FileError) return reply.code(e.status).send({ error: e.message });
      throw e;
    }

    const contact: [string, string][] = [["Name", d.name], ["Firma", d.firma], ["E-Mail", d.email], ["Telefon", d.telefon]];
    await deliver(req, {
      folderName: `${d.formular} ${(d.firma || d.name).slice(0, 50)}`,
      subject: `${d.formular}: neue Anfrage von ${d.firma || d.name}`,
      title: `${d.formular}: neue Anfrage über die Website`,
      replyTo: d.email,
      blocks: [
        { rows: contact.filter(([, v]) => v) },
        ...d.abschnitte.map((s) => ({
          title: s.titel,
          rows: s.antworten.map((x): [string, string] => [x.frage, [x.antwort || "–", x.anmerkung && `Anmerkung: ${x.anmerkung}`].filter(Boolean).join("\n")]),
        })),
      ],
      files,
    });
    return reply.code(201).send({ ok: true });
  });
}

const blocksAsText = (blocks: Block[]) => blocks
  .map((b) => [...(b.title ? [b.title.toUpperCase()] : []), ...b.rows.map(([k, v]) => `${k}${/[?:]$/.test(k) ? "" : ":"} ${v}`)].join("\n"))
  .join("\n\n");

function websiteMail(a: { to: string; subject: string; title: string; replyTo: string; blocks: Block[]; folder: string; files: Attachments }): Mail {
  const attachments = fitting(a.files);
  const place = `Gespeichert unter: ${a.folder}`;
  const left = a.files.filter((f) => !attachments.includes(f)).map((f) => f.filename);
  const missing = left.length ? `Das ist zu groß für eine E-Mail und liegt nur im Ordner: ${left.join(", ")}` : "";
  const replyTo = z.email().safeParse(a.replyTo).data;
  const row = ([k, v]: [string, string]) =>
    `<tr><td style="padding:8px 16px 8px 0;color:#575d66;vertical-align:top;width:45%">${esc(k)}</td><td style="padding:8px 0;white-space:pre-line;vertical-align:top">${esc(v)}</td></tr>`;
  return {
    to: a.to,
    fromName: "Jokesch Website",
    ...(replyTo ? { replyTo } : {}),
    subject: a.subject,
    text: [blocksAsText(a.blocks), "", place, missing].join("\n").trim(),
    html: `<!doctype html><html lang="de"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Arial,sans-serif;color:#0a0a0b">
<table role="presentation" align="center" width="100%" style="max-width:640px;background:#ffffff;border-radius:16px;padding:24px">
<tr><td colspan="2" style="font-size:20px;font-weight:bold;padding-bottom:16px">${esc(a.title)}</td></tr>
${a.blocks.map((b) => [...(b.title ? [`<tr><td colspan="2" style="padding:20px 0 6px;font-weight:bold;border-bottom:1px solid #e1e4e8">${esc(b.title)}</td></tr>`] : []), ...b.rows.map(row)].join("\n")).join("\n")}
<tr><td colspan="2" style="padding-top:20px;color:#575d66">${esc(place)}${missing ? `<br>${esc(missing)}` : ""}</td></tr></table></body></html>`,
    attachments,
  };
}
