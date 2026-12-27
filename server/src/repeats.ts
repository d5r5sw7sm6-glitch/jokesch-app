import { createHash } from "node:crypto";
import { z } from "zod";

/**
 * Wiederholtes Senden: Speichert der Server einen Eintrag und geht nur die Antwort im schlechten Netz verloren, schickt
 * die App denselben Eintrag noch einmal. Damit er nicht doppelt entsteht, vergibt die App je Formular oder Nachricht
 * eine feste Kennung, unter der er gespeichert wird. Ältere App-Versionen schicken keine, dann vergibt sie der Server.
 */
export const requestId = z.string().uuid().transform((s) => s.toLowerCase()).optional();

const KEEP = 2000;
/** Kennung → Prüfsumme des gespeicherten Inhalts, nur seit dem letzten Start des Servers */
const saved = new Map<string, string>();

const hash = (body: unknown) => createHash("sha256").update(JSON.stringify(body)).digest("base64");

/** Nach dem Speichern merken, womit die Kennung angelegt wurde */
export function rememberSaved(id: string | undefined, body: unknown) {
  if (!id) return;
  saved.set(id, hash(body));
  if (saved.size > KEEP) saved.delete(saved.keys().next().value!);
}

/** Schon gespeichert und inzwischen im Formular geändert: melden, statt die Änderung still zu verwerfen */
export function refuseChanged(id: string | undefined, body: unknown) {
  const before = id && saved.get(id);
  if (before && before !== hash(body)) {
    throw conflict("Der erste Versuch ist schon gespeichert, nur die Antwort kam nicht an. Bitte schließe das Formular und ändere den Eintrag in der Liste.");
  }
}

/** Unter der Kennung liegt etwas, das nicht von diesem Benutzer stammt */
export const takenId = () => conflict("Das ließ sich nicht speichern. Bitte schließe das Formular und versuche es noch einmal.");

const conflict = (message: string) => Object.assign(new Error(message), { statusCode: 409 });
