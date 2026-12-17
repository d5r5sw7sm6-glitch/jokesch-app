import { mkdir } from "node:fs/promises";
import { buildApp } from "./app.js";
import { ensureAdmin } from "./auth.js";
import { loadConfig } from "./config.js";
import { createDb } from "./db.js";
import { migrate } from "./migrate.js";
import { Storage } from "./storage.js";

// Unraid-Konvention: Dateien für alle Freigabe-Benutzer les- und schreibbar (wie "New Permissions")
process.umask(0o000);

const config = loadConfig();
const db = createDb(config.DATABASE_URL);
await migrate(db);
if (await ensureAdmin(db, config.ADMIN_USERNAME, config.ADMIN_PASSWORD)) {
  console.log(`Admin "${config.ADMIN_USERNAME}" angelegt. Bitte das Passwort nach der ersten Anmeldung ändern.`);
}
await mkdir(config.STORAGE_DIR, { recursive: true });
const app = buildApp({ db, storage: new Storage(config.STORAGE_DIR), config, logger: true });
await app.listen({ port: config.PORT, host: "0.0.0.0" });
