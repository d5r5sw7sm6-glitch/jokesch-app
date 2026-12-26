import { z } from "zod";

const schema = z.object({
  PORT: z.coerce.number().default(8080),
  DATABASE_URL: z.string().min(1),
  /** Speicherort der Projektordner im Container (auf Unraid z. B. /mnt/user/Projekte gemountet) */
  STORAGE_DIR: z.string().default("/data/projekte"),
  /** Öffentliche Adresse des App-Servers für Kunden-Links, z. B. https://app.jokesch.net */
  PUBLIC_URL: z
    .preprocess((v) => (typeof v === "string" && v.trim() === "" ? undefined : v), z.string().url().optional())
    .transform((u) => u?.replace(/\/+$/, "")),
  /** Erster Admin: wird beim Start angelegt, wenn es den Benutzer noch nicht gibt */
  ADMIN_USERNAME: z.string().trim().optional(),
  ADMIN_PASSWORD: z.string().optional(),
  /** Unterordner, die in jedem neuen Projekt angelegt werden */
  PROJECT_FOLDERS: z
    .string()
    .default("Fotos,Dokumente,Pläne,Kunde")
    .transform((s) => s.split(",").map((x) => x.trim()).filter(Boolean)),
  /** Google-Kalender: Pfad zur JSON-Schlüsseldatei des Dienstkontos (im Container, nie ins Repo) */
  GOOGLE_SERVICE_ACCOUNT_FILE: z.string().trim().optional(),
  /** Google-Kalender: Kalender-ID („Kalender integrieren“ in den Kalender-Einstellungen) */
  GOOGLE_CALENDAR_ID: z.string().trim().optional(),
  /** HIW-Kundensuche: SQL Server von HIW im LAN (Host/IP, nie ins Repo) und Lese-Konto */
  HIW_SQL_HOST: z.string().trim().optional(),
  HIW_SQL_PORT: z.coerce.number().default(1433),
  HIW_SQL_DATABASE: z.string().trim().default("rendite"),
  HIW_SQL_USER: z.string().trim().optional(),
  /** Datei mit dem Passwort des Lese-Kontos (im Container, z. B. /secrets/hiw_sql_password) */
  HIW_SQL_PASSWORD_FILE: z.string().trim().optional(),
  /** Postfach für E-Mails bei neuen Überstunden- und Freizeitanträgen (SMTP), siehe docs/ueberstunden.md */
  SMTP_HOST: z.string().trim().optional(),
  SMTP_PORT: z.coerce.number().default(587),
  SMTP_USER: z.string().trim().optional(),
  /** Absender-Adresse; leer = SMTP_USER */
  SMTP_FROM: z.string().trim().optional(),
  /** Datei mit dem Passwort des Postfachs (im Container, z. B. /secrets/smtp_password) */
  SMTP_PASSWORD_FILE: z.string().trim().optional(),
  /** Pläne von der Architektenseite der Website, siehe docs/website.md. Empfänger; leer = Funktion aus */
  WEBSITE_MAIL_TO: z.string().trim().optional(),
  /** Adressen der Website, die Pläne schicken dürfen */
  WEBSITE_ORIGINS: z
    .string()
    .default("https://jokesch.de,https://www.jokesch.de")
    .transform((s) => s.split(",").map((x) => x.trim().replace(/\/+$/, "")).filter(Boolean)),
  /** Mitteilungen ans iPhone (Apple Push): .p8-Schlüssel aus dem Entwicklerkonto, siehe docs/mitteilungen.md */
  APNS_KEY_FILE: z.string().trim().optional(),
  APNS_KEY_ID: z.string().trim().optional(),
  APNS_TEAM_ID: z.string().trim().default("2DAZJ2Z5A5"),
  /** Bundle-ID der App */
  APNS_TOPIC: z.string().trim().default("de.jokesch.app"),
  /** Maximale Dateigröße beim Hochladen in MB */
  MAX_UPLOAD_MB: z.coerce.number().default(500),
});

export type Config = z.infer<typeof schema>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  return schema.parse(env);
}
