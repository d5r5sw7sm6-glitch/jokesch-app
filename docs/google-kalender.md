# Google-Kalender in der App

Die App zeigt den gemeinsamen Firmenkalender aus Google Kalender. Es ist **derselbe Kalender,
den der HIW-Kalender-Sync** auf dem HIW-Server abgleicht. Dadurch gilt:

- Termine aus HIW erscheinen in der App (mit dem Hinweis „HIW“ und der Terminnummer).
- Termine, die in der App angelegt werden, landen zuerst in Google und kommen über den Sync
  nach wenigen Minuten auch in HIW an.
- Ändern und Löschen wirkt ebenso in alle Richtungen.

## Wie die Anbindung funktioniert

- Der App-Server meldet sich mit einem **Google-Dienstkonto** an (technisches Konto, kein
  persönliches Google-Login). Die Mitarbeiter brauchen kein Google-Konto, sie nutzen ihren
  normalen App-Login.
- Der Kalender muss für die Adresse des Dienstkontos mit **„Änderungen an Terminen vornehmen“**
  freigegeben sein. Das ist für das Dienstkonto des HIW-Syncs bereits der Fall.
- In der App angelegte Termine tragen den Ersteller in `extendedProperties.private`
  (`app_user_id`, `app_user_name`). Die HIW-Nummer (`hiw_nr`) setzt nur der HIW-Sync.
- Rechte: Alle sehen alle Termine und dürfen neue anlegen. Mitarbeiter ändern und löschen nur
  eigene App-Termine; Admins, Projektleiter und Werkstattleiter (Funktion „Alle Termine ändern“) alle, auch HIW-Termine.

## Einrichtung auf Unraid

1. Den Schlüssel des Dienstkontos (JSON-Datei) in den Ordner `SECRETS_DIR` legen
   (Standard `/mnt/user/appdata/jokesch-app/secrets/google_service_account.json`).
   Die Datei muss für den Container-Benutzer `99:100` (nobody:users) lesbar sein.
   **Nie ins Git-Repository legen** – das Repository ist öffentlich.
   Entweder denselben Schlüssel wie der HIW-Sync verwenden oder (sauberer) im selben
   Google-Cloud-Projekt einen zweiten Schlüssel für dasselbe Dienstkonto erzeugen; dann lässt
   sich der App-Schlüssel getrennt sperren.
2. In `.env` die Kalender-ID eintragen: `GOOGLE_CALENDAR_ID=…`. Sie steht in Google Kalender
   unter *Einstellungen und Freigabe → Kalender integrieren* (und in HIW_AI in der Tabelle
   `sync_kalender`, Spalte `kalender_id`).
3. Container neu starten. Im Log steht dann „Google-Kalender eingerichtet (Dienstkonto …)“.

Ohne diese Werte läuft die App normal weiter; der Kalender meldet dann „noch nicht eingerichtet“.

## Schnittstelle des App-Servers

| Methode | Pfad | Zweck |
|---|---|---|
| GET | `/api/calendar/events?from=&to=` | Termine im Zeitraum (Standard: ab gestern, 60 Tage; max. 400 Tage) |
| GET | `/api/calendar/search?q=` | Volltextsuche in Titel, Ort, Notiz und Ersteller, zwei Jahre zurück und ein Jahr voraus; je 100 kommende und vergangene Treffer |
| POST | `/api/calendar/events` | Termin anlegen: `title`, `start`, `end`, `allDay`, `location`, `description` |
| PATCH | `/api/calendar/events/:id` | Termin ändern (Beginn und Ende nur zusammen) |
| DELETE | `/api/calendar/events/:id` | Termin löschen |

Ganztägige Termine: `start`/`end` als `yyyy-MM-dd`, das Ende ist wie bei Google exklusiv
(Tag nach dem letzten Tag). Jeder Termin kommt mit `editable` zurück.
