import { z } from "zod";

const schema = z.object({
  PORT: z.coerce.number().default(8080),
  DATABASE_URL: z.string().min(1),
  /** Öffentliche Basis-Adresse der OpenCloud, z. B. https://cloud.jokesch.de */
  OPENCLOUD_URL: z.string().url().transform((u) => u.replace(/\/+$/, "")),
  /** Kommagetrennte OpenCloud-Benutzernamen, die beim ersten Login Admin werden */
  ADMIN_USERNAMES: z
    .string()
    .default("")
    .transform((s) => s.split(",").map((x) => x.trim().toLowerCase()).filter(Boolean)),
  /** Unterordner, die in jedem neuen Projekt-Space angelegt werden */
  PROJECT_FOLDERS: z
    .string()
    .default("Fotos,Dokumente,Pläne,Kunde")
    .transform((s) => s.split(",").map((x) => x.trim()).filter(Boolean)),
});

export type Config = z.infer<typeof schema>;

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  return schema.parse(env);
}
