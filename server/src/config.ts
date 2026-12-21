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
  /** Maximale Dateigröße beim Hochladen in MB */
  MAX_UPLOAD_MB: z.coerce.number().default(500),
});

export type Config = z.infer<typeof schema>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  return schema.parse(env);
}
