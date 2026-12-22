import { mkdir } from "node:fs/promises";
import { buildApp } from "./app.js";
import { ensureAdmin } from "./auth.js";
import { GoogleCalendar } from "./calendar.js";
import { HiwSqlCustomers } from "./hiw.js";
import { loadConfig } from "./config.js";
import { createDb } from "./db.js";
import { SmtpMailer } from "./mail.js";
import { migrate } from "./migrate.js";
import { DATA_FOLDER, Storage } from "./storage.js";

// Unraid-Konvention: Dateien für alle Freigabe-Benutzer les- und schreibbar (wie "New Permissions")
process.umask(0o000);

const config = loadConfig();
const db = createDb(config.DATABASE_URL);
// Nach einem Neustart der VM ist die Datenbank evtl. noch nicht bereit: bis zu 2 Minuten warten statt abzustürzen
for (let attempt = 1; ; attempt++) {
  try {
    await migrate(db);
    break;
  } catch (e) {
    if (attempt >= 60) throw e;
    console.error(`Datenbank noch nicht bereit (Versuch ${attempt}): ${(e as Error).message}`);
    await new Promise((r) => setTimeout(r, 2000));
  }
}
if (await ensureAdmin(db, config.ADMIN_USERNAME, config.ADMIN_PASSWORD)) {
  console.log(`Admin "${config.ADMIN_USERNAME}" angelegt. Bitte das Passwort nach der ersten Anmeldung ändern.`);
}
await mkdir(config.STORAGE_DIR, { recursive: true });
const storage = new Storage(config.STORAGE_DIR);
// Bereich „Daten“ sofort anlegen, damit er im Netzlaufwerk schon da ist, bevor ihn jemand in der App öffnet
await storage.createFolder("", DATA_FOLDER).catch((e) => console.error(`Ordner „${DATA_FOLDER}“ fehlt: ${(e as Error).message}`));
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
let hiw: HiwSqlCustomers | null = null;
if (config.HIW_SQL_HOST && config.HIW_SQL_USER && config.HIW_SQL_PASSWORD_FILE) {
  try {
    hiw = await HiwSqlCustomers.fromEnv({
      host: config.HIW_SQL_HOST,
      port: config.HIW_SQL_PORT,
      database: config.HIW_SQL_DATABASE,
      user: config.HIW_SQL_USER,
      passwordFile: config.HIW_SQL_PASSWORD_FILE,
    });
    console.log(`HIW-Kundensuche eingerichtet (Konto ${config.HIW_SQL_USER}).`);
  } catch (e) {
    console.error(`HIW-Kundensuche aus: ${(e as Error).message}`);
  }
} else {
  console.log("HIW-Kundensuche nicht eingerichtet (HIW_SQL_HOST, HIW_SQL_USER oder HIW_SQL_PASSWORD_FILE fehlt).");
}
let mailer: SmtpMailer | null = null;
if (config.SMTP_HOST && config.SMTP_USER && config.SMTP_PASSWORD_FILE) {
  try {
    mailer = await SmtpMailer.fromEnv({
      host: config.SMTP_HOST,
      port: config.SMTP_PORT,
      user: config.SMTP_USER,
      from: config.SMTP_FROM || config.SMTP_USER,
      passwordFile: config.SMTP_PASSWORD_FILE,
    });
    console.log(`E-Mail-Versand eingerichtet (${config.SMTP_USER}).`);
  } catch (e) {
    console.error(`E-Mail-Versand aus: ${(e as Error).message}`);
  }
} else {
  console.log("E-Mail-Versand nicht eingerichtet (SMTP_HOST, SMTP_USER oder SMTP_PASSWORD_FILE fehlt).");
}
const app = buildApp({ db, storage, config, calendar, hiw, mailer, logger: true });
await app.listen({ port: config.PORT, host: "0.0.0.0" });
