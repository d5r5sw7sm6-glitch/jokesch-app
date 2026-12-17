# Jokesch Firmen-App

Interne App für das Jokesch-Team: Kunden und Projekte mit eigenem OpenCloud-Ordner,
Foto- und Datei-Upload vom iPhone, Chat pro Projekt, Firmen-Chat, gemeinsamer
Google-Kalender und Benutzerverwaltung. Design nach [jokesch.de/2026](https://jokesch.de/2026).

Plan und Architektur: [Jokesch Firmen-App: Architektur und Plan](https://claude.ai/artifact/2fiexkeVqCkeHuykNcofos)

| Ordner | Inhalt |
| --- | --- |
| `server/` | App-Server (Node.js 22, TypeScript, Fastify, PostgreSQL) |
| `ios/` | iPhone-App (SwiftUI, iOS 17), Projekt wird mit XcodeGen erzeugt |
| `docs/` | Einrichtung von OpenCloud und Unraid |
| `web/` | Web-Version fürs Büro (folgt in Phase 5) |

## Stand (Phase 1 und Teile von Phase 2)

- Anmeldung mit dem OpenCloud-Konto (OpenID Connect mit PKCE), Token im Schlüsselbund
- Mitarbeiter werden beim ersten Login angelegt; Admins vergeben Rollen (Admin, Projektleiter, Mitarbeiter) und sperren Konten
- Kunden und Projekte; jedes Projekt bekommt automatisch einen OpenCloud-Space mit Unterordnern (`Fotos`, `Dokumente`, `Pläne`, `Kunde`)
- Projektmitglieder (einzeln oder „alle Mitarbeiter“) werden als Bearbeiter in den Space eingetragen und wieder entfernt
- Kunden-Freigabe: Link mit Passwort auf einen Projektordner (Server-Endpunkt, App-Oberfläche folgt)
- Datenbank-Tabellen für Chats sind angelegt (Chat-Funktion folgt in Phase 3)

## Server lokal starten

```bash
cd server
npm install
export DATABASE_URL=postgres://localhost/jokesch OPENCLOUD_URL=https://cloud.example.de ADMIN_USERNAMES=admin
npm run dev            # startet auf Port 8080, spielt Migrationen automatisch ein
TEST_DATABASE_URL=postgres://localhost/jokesch_test npm test
```

### API (alle Pfade unter `/api`, Header `Authorization: Bearer <OpenCloud-Token>`)

| Methode | Pfad | Wer |
| --- | --- | --- |
| GET | `/me`, `/users` | alle |
| PATCH | `/users/:id` (`role`, `active`) | Admin |
| GET | `/customers` | alle (Mitarbeiter nur Kunden ihrer Projekte) |
| POST / PATCH | `/customers`, `/customers/:id` | Admin, Projektleiter |
| GET | `/projects`, `/projects/:id` | sichtbare Projekte |
| POST | `/projects` | Admin, Projektleiter |
| PUT | `/projects/:id/members` | Admin, Projektleiter |
| PUT | `/projects/:id/contacts` (Architekt, Handwerker) | Admin, Projektleiter |
| POST | `/projects/:id/shares` (`folder`, `password`, `expiresAt`) | Admin, Projektleiter |

## iPhone-App bauen

```bash
brew install xcodegen
cd ios
cp Config.example.xcconfig Config.xcconfig   # Adressen und Apple-Team eintragen
xcodegen
open JokeschApp.xcodeproj
```

Vorher muss der OIDC-Client `JokeschApp` in OpenCloud eingetragen sein, siehe [docs/opencloud.md](docs/opencloud.md).

## Auf Unraid betreiben

Siehe [docs/unraid.md](docs/unraid.md).
