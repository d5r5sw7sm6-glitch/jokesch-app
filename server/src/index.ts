import { mkdir } from "node:fs/promises";
import { buildApp } from "./app.js";
import { ensureAdmin } from "./auth.js";
import { Bookings } from "./booking.js";
import { sendBookingMails } from "./booking-reminders.js";
import { GoogleCalendar } from "./calendar.js";
import { checkCalendar } from "./calendar-watch.js";
import { HiwSqlCustomers } from "./hiw.js";
import { loadConfig } from "./config.js";
import { createDb } from "./db.js";
import { SmtpMailer } from "./mail.js";
import { migrate } from "./migrate.js";
import { dueReminders } from "./leave.js";
import { LeaveCalendar } from "./leave-calendar.js";
import { News } from "./news.js";
import { PrivateCalendars } from "./private-calendar.js";
import { ProMapStore } from "./promap.js";
import { ApplePush } from "./push.js";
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
const promap = new ProMapStore(db, config.STORAGE_DIR);
await promap.init().catch((e) => console.error(`Ordner für ProMap nicht bereit: ${(e as Error).message}`));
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
    console.log(`HIW-Kundensuche eingerichtet (Konto ${config.HIW_SQL_USER}, ${
      hiw.verified ? "Zertifikat wird geprüft" : "Zertifikat wird NICHT geprüft, hiw_sql_cert.pem fehlt"}).`);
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
let push: ApplePush | null = null;
if (config.APNS_KEY_FILE && config.APNS_KEY_ID) {
  try {
    push = await ApplePush.fromFile({
      file: config.APNS_KEY_FILE, keyId: config.APNS_KEY_ID, teamId: config.APNS_TEAM_ID, topic: config.APNS_TOPIC,
    });
    console.log(`Mitteilungen ans iPhone eingerichtet (Schlüssel ${config.APNS_KEY_ID}).`);
  } catch (e) {
    console.error(`Mitteilungen ans iPhone aus: ${(e as Error).message}`);
  }
} else {
  console.log("Mitteilungen ans iPhone nicht eingerichtet (APNS_KEY_ID oder APNS_KEY_FILE fehlt).");
}
const news = new News(db, push);
const leaveCalendar = new LeaveCalendar(db, calendar);
const privateCalendars = new PrivateCalendars(db, calendar);
const bookings = new Bookings(db, calendar);
const app = buildApp({ db, storage, config, calendar, leaveCalendar, privateCalendars, bookings, hiw, mailer, news, logger: true });
await app.listen({ port: config.PORT, host: "0.0.0.0" });

if (calendar) {
  // Neue, geänderte und abgesagte Termine erkennen, auch wenn sie aus HIW oder direkt aus Google kommen
  const source = calendar;
  const check = async () => {
    try {
      const changes = await checkCalendar(db, source);
      if (changes.length) news.calendar(changes);
    } catch (e) {
      app.log.warn(`Termine nicht auf Neuigkeiten geprüft: ${(e as Error).message}`);
    }
    setTimeout(check, 2 * 60_000);
  };
  void check();
}

// Freie Tage im Kalender: gelöschte wiederherstellen, bei einem Ausfall Verpasstes nachholen; im Herbst an Resturlaub erinnern
const checkLeave = async () => {
  await leaveCalendar.checkAll();
  const due = await dueReminders(db);
  if (due.length) news.leaveReminder(due);
};
const leaveLoop = () => void checkLeave().catch((e) => app.log.warn(`Urlaub nicht geprüft: ${(e as Error).message}`));
leaveLoop();
setInterval(leaveLoop, 60 * 60_000);

// Private Zeiten im Kalender: ebenso
void privateCalendars.checkAll();
setInterval(() => void privateCalendars.checkAll(), 60 * 60_000);

// Suchtexte von Mappen, die schon vor der Suche da waren; danach ist hier nichts mehr zu tun
void promap.indexMissing().then(
  ({ indexed, failed }) => { if (indexed || failed) app.log.info(`ProMap-Suche: ${indexed} Dateien nachgetragen, ${failed} nicht lesbar`); },
  (e) => app.log.warn(`ProMap-Suche nicht nachgetragen: ${(e as Error).message}`),
);

// Papierkorb und alte Fassungen von ProMap: beim Start und danach täglich aufräumen
const cleanProMap = () =>
  promap.cleanup().catch((e) => app.log.warn(`ProMap nicht aufgeräumt: ${(e as Error).message}`));
void cleanProMap();
setInterval(cleanProMap, 24 * 60 * 60_000);

// Terminbuchung: Angaben von Kunden löschen, deren Termin lange vorbei ist
const cleanBookings = () => bookings.cleanup().catch((e) => app.log.warn(`Alte Buchungen nicht gelöscht: ${(e as Error).message}`));
void cleanBookings();
setInterval(cleanBookings, 24 * 60 * 60_000);

// Terminbuchung: Erinnerung am Tag vorher, Bitte um eine Bewertung am Tag danach
const bookingMails = () => sendBookingMails({ db, bookings, mailer, publicUrl: config.PUBLIC_URL }, app.log)
  .catch((e) => app.log.warn(`Erinnerungen an Termine nicht verschickt: ${(e as Error).message}`));
void bookingMails();
setInterval(bookingMails, 10 * 60_000);
