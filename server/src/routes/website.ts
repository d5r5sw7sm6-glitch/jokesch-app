import { Readable } from "node:stream";
import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { TIME_ZONE } from "../calendar.js";
import { esc } from "../html.js";
import type { Mail, Mailer } from "../mail.js";
import { DATA_FOLDER, safeName, type Storage } from "../storage.js";
import { addressKey } from "../throttle.js";

/** Pläne von der Website liegen unter „Daten“, damit sie auch in der App zu sehen sind. */
export const WEBSITE_FOLDER = "Website-Anfragen";

const MB = 1024 * 1024;
const MAX_PLAN = 20 * MB;
/** Größere Anhänge lehnen viele Postfächer ab; der Plan liegt dann nur im Ordner. */
const MAX_ATTACHMENT = 10 * MB;
/** Beide Dateien kommen als Base64, das braucht ein Drittel mehr Platz. */
const BODY_LIMIT = Math.ceil((MAX_PLAN + 5 * MB) * 1.4);
const HOUR = 60 * 60_000;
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

/** Erkennt den Dateityp am Inhalt, nicht am mitgeschickten Namen. */
function kindOf(b: Buffer): { ext: string; contentType: string } | undefined {
  if (b.subarray(0, 5).toString("latin1") === "%PDF-") return { ext: ".pdf", contentType: "application/pdf" };
  if (b.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff]))) return { ext: ".jpg", contentType: "image/jpeg" };
  if (b.subarray(0, 8).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))) return { ext: ".png", contentType: "image/png" };
  return undefined;
}

/** „2026-12-26 11.41“ (deutsche Zeit) */
const stamp = () => new Intl.DateTimeFormat("sv-SE", { timeZone: TIME_ZONE, dateStyle: "short", timeStyle: "short" })
  .format(new Date()).replace(":", ".");

/** Planübergabe von der Architektenseite der Website: öffentlich, deshalb eng begrenzt. */
export function websiteRoutes(app: FastifyInstance, o: {
  storage: Storage;
  mailer: Mailer | null;
  /** Empfänger der Pläne; leer = Funktion aus */
  mailTo: string | undefined;
  /** Adressen der Website, die senden dürfen */
  origins: string[];
}) {
  const recent = new Map<string, number[]>();
  let running = 0;

  /** Zählt vor dem Lesen des Inhalts, damit niemand den Server mit großen Anfragen aufhält. */
  function take(ip: string): boolean {
    const now = Date.now();
    let total = 0;
    for (const [key, times] of recent) {
      const left = times.filter((t) => now - t < HOUR);
      if (left.length) recent.set(key, left);
      else recent.delete(key);
      total += left.length;
    }
    const key = addressKey(ip, 4);
    const own = recent.get(key) ?? [];
    if (own.length >= PER_ADDRESS || total >= PER_HOUR) return false;
    recent.set(key, [...own, now]);
    return true;
  }

  function allowOrigin(req: FastifyRequest, reply: FastifyReply): boolean {
    reply.header("vary", "Origin");
    const origin = req.headers.origin;
    if (!o.mailTo || !origin || !o.origins.includes(origin)) return false;
    reply.header("access-control-allow-origin", origin);
    return true;
  }

  app.options("/website/plan", async (req, reply) => {
    if (!allowOrigin(req, reply)) return reply.code(403).send();
    return reply.header("access-control-allow-methods", "POST").header("access-control-allow-headers", "content-type")
      .header("access-control-max-age", "86400").code(204).send();
  });

  app.post("/website/plan", {
    bodyLimit: BODY_LIMIT,
    onRequest: async (req, reply) => {
      if (!allowOrigin(req, reply)) return reply.code(403).send({ error: "Nicht erlaubt" });
      if (running >= MAX_PARALLEL) return reply.code(503).send({ error: "Gerade kommen viele Pläne an. Bitte gleich noch einmal versuchen." });
      if (!take(req.ip)) return reply.code(429).send({ error: "Zu viele Anfragen. Bitte später noch einmal versuchen oder anrufen." });
      running++;
      reply.raw.once("close", () => { running--; });
    },
  }, async (req, reply) => {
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

    const folder = `${WEBSITE_FOLDER}/${safeName(`${stamp()} ${(d.buero || d.name).slice(0, 80)}`)}`;
    const text = facts.map(([k, v]) => `${k}: ${v}`).join("\r\n");
    for (const f of [...files, { filename: "Angaben.txt", content: Buffer.from(`${text}\r\n`) }]) {
      await o.storage.save(DATA_FOLDER, `${folder}/${f.filename}`, Readable.from([f.content]), BODY_LIMIT);
    }

    // Der Plan ist gespeichert: Ein Fehler beim Mailversand soll den Absender nicht zum zweiten Versuch auffordern
    const mail = planMail(o.mailTo!, d, facts, `${DATA_FOLDER}/${folder}`, files);
    if (!o.mailer) req.log.error(`Plan gespeichert, aber kein Postfach eingerichtet: ${folder}`);
    else await o.mailer.send(mail).catch((e) => req.log.error(`Plan gespeichert, E-Mail nicht verschickt: ${(e as Error).message}`));
    return reply.code(201).send({ ok: true });
  });
}

function planMail(to: string, d: z.infer<typeof input>, facts: [string, string][], folder: string, files: NonNullable<Mail["attachments"]>): Mail {
  let size = 0;
  const attachments = files.filter((f) => (size += f.content.length) <= MAX_ATTACHMENT);
  const place = `Gespeichert unter: ${folder}`;
  const missing = attachments.length < files.length ? "Der Plan ist zu groß für eine E-Mail und liegt nur im Ordner." : "";
  const replyTo = z.email().safeParse(d.kontakt).data;
  return {
    to,
    fromName: "Jokesch Website",
    ...(replyTo ? { replyTo } : {}),
    subject: `Neuer Plan von ${d.buero || d.name}`,
    text: [...facts.map(([k, v]) => `${k}: ${v}`), "", place, missing].join("\n").trim(),
    html: `<!doctype html><html lang="de"><body style="margin:0;padding:24px;background:#f4f5f7;font-family:Arial,sans-serif;color:#0a0a0b">
<table role="presentation" align="center" width="100%" style="max-width:560px;background:#ffffff;border-radius:16px;padding:24px">
<tr><td colspan="2" style="font-size:20px;font-weight:bold;padding-bottom:16px">Neuer Plan über die Website</td></tr>
${facts.map(([k, v]) => `<tr><td style="padding:8px 16px 8px 0;color:#575d66;vertical-align:top">${esc(k)}</td><td style="padding:8px 0;white-space:pre-line">${esc(v)}</td></tr>`).join("\n")}
<tr><td colspan="2" style="padding-top:20px;color:#575d66">${esc(place)}${missing ? `<br>${missing}` : ""}</td></tr></table></body></html>`,
    attachments,
  };
}
