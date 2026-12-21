import { mkdir } from "node:fs/promises";
import { buildApp } from "./app.js";
import { ensureAdmin } from "./auth.js";
import { GoogleCalendar } from "./calendar.js";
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
let calendar: GoogleCalendar | null = null;
if (config.GOOGLE_SERVICE_ACCOUNT_FILE && config.GOOGLE_CALENDAR_ID) {
  try {
    calendar = await GoogleCalendar.fromFile(config.GOOGLE_SERVICE_ACCOUNT_FILE, config.GOOGLE_CALENDAR_ID);
    console.log(`Google-Kalender eingerichtet (Dienstkonto ${calendar.serviceAccountEmail}).`);
  } catch (e) {
    // Der Rest der App soll trotzdem laufen; der Kalender meldet dann „nicht eingerichtet“.
    console.error(`Google-Kalender aus: ${(e as Error).message}`);
  }
} else {
  console.log("Google-Kalender nicht eingerichtet (GOOGLE_CALENDAR_ID oder GOOGLE_SERVICE_ACCOUNT_FILE fehlt).");
}
const app = buildApp({ db, storage: new Storage(config.STORAGE_DIR), config, calendar, logger: true });
await app.listen({ port: config.PORT, host: "0.0.0.0" });
