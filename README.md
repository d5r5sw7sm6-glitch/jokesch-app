# Jokesch Firmen-App

Interne App für das Jokesch-Team: Kunden und Projekte mit eigenem Projektordner auf dem
Unraid-Server, Foto- und Datei-Upload vom iPhone/iPad, Kunden-Links, Chat pro Projekt,
Firmen-Chat, gemeinsamer Google-Kalender und Benutzerverwaltung. Läuft komplett auf Unraid,
ohne OpenCloud. Design nach [jokesch.de/2026](https://jokesch.de/2026).

Plan und Architektur: [Jokesch Firmen-App: Architektur und Plan](https://claude.ai/artifact/2fiexkeVqCkeHuykNcofos)

| Ordner | Inhalt |
| --- | --- |
| `server/` | App-Server (Node.js 22, TypeScript, Fastify, PostgreSQL) |
| `ios/` | App für iPhone und iPad (SwiftUI, iOS 17), Projekt wird mit XcodeGen erzeugt |
| `docs/` | Einrichtung auf Unraid, [Übergabe für mitarbeitende Agenten](docs/HANDOFF.md) |
| `web/` | Web-Version fürs Büro (folgt in Phase 5) |

## Stand

- Eigene Anmeldung mit Benutzername und Passwort (scrypt), Abmeldung erst nach 90 Tagen ohne Nutzung, Bremse gegen Passwort-Raten
- Admins legen Konten an, vergeben Rollen (Admin, Werkstattleiter, Buchhaltung, Projektleiter, Mitarbeiter), setzen Passwörter zurück und sperren Konten
- Kunden und Projekte; jedes Projekt bekommt automatisch einen Ordner `Kunde/Projekt` mit Unterordnern (`Fotos`, `Dokumente`, `Pläne`, `Kunde`) auf der Unraid-Freigabe
- Dateien hochladen, ansehen, herunterladen, löschen (Projektleiter/Admin)
- Projekte archivieren und wiederherstellen (wer sie angelegt hat, und Admins): Der Ordner wandert nach `Archiv/Kunde/Projekt`, in der App findet sie nur noch die Projektsuche, zum Ansehen
- Kunden-Links auf einen Projektordner, optional mit Passwort und Ablaufdatum, öffentliche Seite unter `/s/<token>`
- Werkstattleiter dürfen anfangs alles wie ein Admin; ein Admin schaltet einzelne Funktionen ab (siehe unten)
- Mitglieder legen Admins und Werkstattleiter fest
- Gemeinsamer Google-Kalender (derselbe wie der HIW-Sync): Termine ansehen, anlegen, ändern, löschen, siehe [docs/google-kalender.md](docs/google-kalender.md)
- Chat (Firmen-Chat und Projekt-Chats, Fotos, Dateien, Reaktionen, Standort) läuft über den Server
- Neuigkeiten („Nur für dich“ und „Neues für alle“), Zahl am App-Symbol und Mitteilungen: [docs/mitteilungen.md](docs/mitteilungen.md)
- Überstunden und Freizeit: Stundenkonto, Spracheingabe, Freigabe (App, E-Mail, Browser), Übersicht und Excel, siehe [docs/ueberstunden.md](docs/ueberstunden.md)
- Urlaub: Konten, Anträge, Betriebsferien, Firmenkalender und Abbau von Überstunden, siehe [docs/urlaub.md](docs/urlaub.md)
- Online-Terminbuchung für die Website: freie Zeiten aus dem Firmenkalender, Bestätigung per E-Mail, Absage per Link, Verwaltung unter `/terminbuchung`, siehe [docs/terminbuchung.md](docs/terminbuchung.md)

## Server lokal starten

```bash
cd server
npm install
export DATABASE_URL=postgres://localhost/jokesch STORAGE_DIR=/tmp/projekte ADMIN_USERNAME=admin ADMIN_PASSWORD=start-passwort
npm run dev            # startet auf Port 8080, spielt Migrationen automatisch ein
TEST_DATABASE_URL=postgres://localhost/jokesch_test npm test
```

### Werkstattleiter

Admins schalten jede Funktion einzeln (*Mehr → Mitarbeiter und Rollen → Funktionen freischalten*). Mit der Rolle gehen
alle an, ohne sie wieder aus. In der API-Tabelle gilt ein Werkstattleiter überall dort als berechtigt, wo sein Schalter an ist.

| Funktion | Feld |
| --- | --- |
| Alle Projekte sehen, auch ohne Mitglied zu sein | `canSeeAllProjects` |
| Kunden und Projekte verwalten: anlegen, Mitglieder, Kunden-Links, Dateien löschen | `canManageProjects` |
| Alle Termine ändern und löschen | `canEditCalendar` |
| Mitarbeiter verwalten: Konten, Passwörter, Rechte für Überstunden | `canManageUsers` |
| Überstunden | siehe [docs/ueberstunden.md](docs/ueberstunden.md) |

Konten von Admins, Werkstattleitern und Buchhaltung ändert nur ein Admin, sonst könnte sich ein Werkstattleiter selbst alles freischalten.
Die Rolle Projektleiter vergibt ein Werkstattleiter nur, wenn er selbst Projekte verwalten und alle Termine ändern darf.

Neue Rechte setzen voraus, dass das Passwort vom Mitarbeiter selbst stammt oder von jemandem, der diese Rechte auch hat. Sonst
zuerst ein neues Passwort setzen. Bei Passwörtern von vor dieser Regel ist das nicht bekannt, dann endet mit neuen Rechten die Anmeldung.

### Buchhaltung

Wie ein Mitarbeiter, dazu gehen mit der Rolle `canViewOvertime`, `canBookTimeOff` und `canManageLeave` an (einzeln abschaltbar)
und ohne sie wieder aus. Nur ein Admin vergibt die Rolle. App-Versionen bis 0.1.6 kennen sie nicht: Ohne den Header
`X-Rollen: buchhaltung` meldet der Server solche Konten als `mitarbeiter`.

### API (Pfade unter `/api`, Header `Authorization: Bearer <Token aus /auth/login>`)

| Methode | Pfad | Wer |
| --- | --- | --- |
| POST | `/auth/login` (`username`, `password`) → `token`, `user` | öffentlich |
| POST | `/auth/logout`, `/me/password` (`current`, `new`) | alle |
| GET | `/me`, `/users` | alle |
| POST | `/users` (`username`, `displayName`, `role`, `password`) | Admin |
| PATCH | `/users/:id` (`role`, `active`, `displayName`, `email`, Funktionen und Rechte) | Admin |
| POST | `/users/:id/password` (`password`) | Admin |
| GET | `/customers` | alle (Mitarbeiter nur Kunden ihrer Projekte) |
| POST / PATCH | `/customers`, `/customers/:id` | Admin, Projektleiter |
| GET | `/projects` (`?archiv=1`: auch archivierte), `/projects/:id` | sichtbare Projekte |
| POST | `/projects/:id/archive`, `/projects/:id/restore` | wer das Projekt angelegt hat, Admin |
| POST | `/projects` | Admin, Projektleiter |
| PUT | `/projects/:id/members` | Admin |
| PUT | `/projects/:id/contacts` (Architekt, Handwerker) | Admin, Projektleiter |
| GET | `/projects/:id/files?path=Fotos` | Projektmitglieder |
| GET | `/projects/:id/files/content?path=Fotos/a.jpg` | Projektmitglieder |
| PUT | `/projects/:id/files?path=Fotos/a.jpg` (Rohdaten, `application/octet-stream`) | Projektmitglieder |
| POST | `/projects/:id/folders` (`path`) | Projektmitglieder |
| DELETE | `/projects/:id/files?path=…` | Admin, Projektleiter |
| GET, PUT, DELETE, POST | `/daten/files`, `/daten/files/content`, `/daten/folders` (wie bei Projekten, Bereich „Daten“) | alle angemeldeten; Löschen nur Admin, Projektleiter |
| GET | `/promap/me`, `/promap/journals`, `/promap/changes?since=…`, `/promap/files/content?path=…` | alle angemeldeten, siehe [docs/promap.md](docs/promap.md) |
| GET | `/promap/visible`, `/promap/shown`, `/promap/search?q=…` | Mappen in der Jokesch-App; zugeordnete nur für Mitglieder des Projekts |
| PUT | `/promap/journals/:id/visibility` | Häkchen und Projekt, nur mit dem Recht `canEditProMap` |
| PUT, DELETE | `/promap/files?path=…`; DELETE auch `/promap/journals/:id` | nur mit dem Recht `canEditProMap`, auch bei Admins |
| GET / POST | `/projects/:id/shares` (`folder`, `password`, `expiresInDays`) | Admin, Projektleiter |
| DELETE | `/projects/:id/shares/:shareId` | Admin, Projektleiter |
| GET | `/chats` (mit `lastMessage`, `unreadCount`), `/projects/:id/chat` | sichtbare Chats |
| GET / POST | `/chats/:id/messages` (`body`, `attachmentIds`, `location`) | Chat-Mitglieder |
| POST | `/chats/:id/attachments?name=a.jpg` (Rohdaten), danach mit der Nachricht senden | Chat-Mitglieder |
| GET | `/chats/:id/attachments/:attachmentId` | Chat-Mitglieder |
| POST | `/chats/:id/messages/:messageId/reactions` (`emoji`, an/aus), `/chats/:id/read` | Chat-Mitglieder |
| GET / POST | `/news`, `/news/read` (`ids`), `/devices` (`token`, `sandbox`) | jeder für sich |
| | `/overtime…` | siehe [docs/ueberstunden.md](docs/ueberstunden.md) |
| | `/leave…` | siehe [docs/urlaub.md](docs/urlaub.md) |

## App bauen (iPhone und iPad)

```bash
brew install xcodegen
cd ios
cp Config.example.xcconfig Config.xcconfig   # Adressen und Apple-Team eintragen
xcodegen
open JokeschApp.xcodeproj
```

In `Config.xcconfig` steht unter `APP_SERVER_URL` die Adresse des App-Servers.

## Auf Unraid betreiben

Siehe [docs/unraid.md](docs/unraid.md).
