# Übergabe für mitarbeitende Agenten

Diese Datei fasst zusammen, was ein neuer Claude-Agent (oder Mensch) wissen muss, um an der
Jokesch Firmen-App weiterzuarbeiten. Stand: 21.12.2026.

> **Das Repository ist öffentlich.** Niemals Zugangsdaten, Passwörter, Tokens, echte
> Kundennamen, private Server-Adressen oder Geräte-/Kontodaten committen. Demo-Daten sind
> erfunden und sollen es bleiben. Echte Werte gehören in `.env` (nicht eingecheckt) bzw.
> lokal in `ios/Config.xcconfig`.

## 1. Ziel der App

Interne App für das Jokesch-Team (rund 10 Mitarbeiter) auf iPhone und iPad, später auch als
Web-Version fürs Büro:

- Kunden und Projekte, jedes Projekt bekommt automatisch einen Ordner auf dem Unraid-Server
- Fotos und Dateien direkt vom iPhone/iPad ins Projekt hochladen
- Kunden-Links: Kunden sehen einzelne, freigegebene Ordner ohne eigenes App-Konto
- Chat pro Projekt und ein Firmen-Chat
- Gemeinsamer Kalender (Entscheidung: Google Kalender, ein geteilter Kalender „Firma“)
- Benutzer und Rollen (Admin, Werkstattleiter, Buchhaltung, Projektleiter, Mitarbeiter)
- Später gewünscht: Anbindung an die Warenwirtschaft **HIW** (Kundendaten, HIW-Kalender)

Oberfläche, Fehlermeldungen, Commits und Doku sind **auf Deutsch**.

## 2. Architektur

```
iPhone/iPad (SwiftUI)  ──HTTPS──►  App-Server (Node 22, Fastify, TypeScript)
                                        │
                                        ├── PostgreSQL (Konten, Kunden, Projekte, Chats, Links)
                                        └── Unraid-Freigabe „Projekte“ (Dateien, auch als Netzlaufwerk)
Kunde im Browser  ──HTTPS──►  /s/<token>  (öffentliche Seite des App-Servers)
```

- **Alles läuft auf einem Unraid-Server** (Docker Compose). Bewusst **ohne OpenCloud**: Die
  App war anfangs an OpenCloud angebunden, das wurde komplett ersetzt. Anmeldung, Dateien und
  Kunden-Links macht der App-Server selbst.
- Datenbank: eigener Postgres-Container (`docker-compose.yml`) oder eine vorhandene PostgreSQL
  mit eigener Datenbank `jokesch` (`docker-compose.external-db.yml`). Redis wird nicht gebraucht.
- Reverse Proxy mit HTTPS vor dem Server; die öffentliche Adresse steht in `.env` als
  `PUBLIC_URL` und in der App als `APP_SERVER_URL`.

### Wichtige Dateien

| Bereich | Datei |
| --- | --- |
| Server-Start, Routen | `server/src/app.ts`, `server/src/index.ts` |
| Anmeldung, Sitzungen, Rollen | `server/src/auth.ts`, `server/src/password.ts` (scrypt) |
| Projektordner, Pfadprüfung | `server/src/storage.ts` (`safeRelative`, `safeName`) |
| API-Routen | `server/src/routes/*.ts` |
| Öffentliche Kunden-Seite | `server/src/routes/shares-public.ts` |
| Datenbank | `server/migrations/00x_*.sql` |
| Tests | `server/test/api.test.ts` (Vitest, echte PostgreSQL) |
| App-Einstieg, Konfiguration | `ios/JokeschApp/App/` |
| API-Client, Modelle, Demo-Daten | `ios/JokeschApp/API/` |
| Anmeldung, Keychain | `ios/JokeschApp/Auth/` |
| Bildschirme | `ios/JokeschApp/Views/` |
| Design | `ios/JokeschApp/Theme/Theme.swift` |
| Xcode-Projekt (wird erzeugt) | `ios/project.yml` |
| Betrieb auf Unraid | `docs/unraid.md` |

Die vollständige API-Tabelle steht in der [README](../README.md) (Abschnitt „API“).

## 3. Aktueller Stand

**Fertig (Server + App):**

- Eigene Anmeldung mit Benutzername und Passwort (scrypt), Abmeldung erst nach 90 Tagen ohne Nutzung, Bremse gegen
  Passwort-Raten, Adressen nach 10 falschen Anmeldungen 24 Stunden gesperrt, Zwei-Faktor-Anmeldung mit
  Authenticator-App, siehe [sicherheit.md](sicherheit.md). Admin legt Konten an, vergibt Rollen, setzt Passwörter zurück, sperrt Konten.
- Kunden (mit Adresse) und Projekte mit Beteiligten (Architekt, Handwerker).
- Automatischer Projektordner `Kunde/Projekt/{Fotos,Dokumente,Pläne,Kunde}`.
- Dateien hochladen, ansehen, herunterladen, im Bereich „Daten“ nach Namen suchen; löschen nur Projektleiter/Admin.
  Wird eine Datei ersetzt (bearbeitetes Foto), bleibt die alte unter „Alte Fassungen“ im Projekt liegen.
- Rechte für Überstunden vergibt nur ein Admin; andere mit Benutzerverwaltung nur Rechte, die sie selbst haben.
- **Archiv:** Ersteller und Admins archivieren Projekte und stellen sie wieder her (`canArchive` vom Server, ohne Recht
  fehlt der Knopf). Status `abgeschlossen` = archiviert, der Ordner liegt dann unter `Archiv/Kunde/Projekt`. Vorhandenes
  wird nie überschrieben, sonst „ (2)“. Archivierte Projekte sind nur zum Ansehen; Chat und Kunden-Links laufen weiter.
  `GET /projects` liefert sie nur mit `?archiv=1`, ältere App-Versionen und das Teilen-Menü sehen sie also nicht.
- Kunden-Links auf einen Ordner, optional mit Passwort und Ablaufdatum, zurückziehbar.
- Mitglieder eines Projekts legen Admins und Werkstattleiter fest.
- iPad-Layout zweispaltig (Liste links, Detail rechts), Querformat auf dem iPad.
- **Demo-Modus** in der App („Demo ansehen“, `DemoStore.swift`): funktioniert ohne Server.

- **Google-Kalender** (Server + App): derselbe Kalender wie der HIW-Kalender-Sync, Anmeldung
  über ein Google-Dienstkonto, siehe [google-kalender.md](google-kalender.md). Auf Unraid noch
  nicht eingerichtet (braucht Schlüsseldatei und `GOOGLE_CALENDAR_ID`).

- **Chat** (Server + App): Firmen-Chat für alle, ein Chat pro Projekt (nur Projektmitglieder),
  Fotos/Dateien anhängen (je höchstens 50 MB), Emojis, Reaktionen, Standort teilen, Ungelesen-Markierung, Firmen-Chat
  immer oben. Routen in `server/src/routes/chats.ts`, Tabellen aus `004_chat.sql`. Anhänge liegen
  in der Datenbank (`chat_attachments`), nicht im Projektordner. Die App holt neue Nachrichten
  per Abfrage (offener Chat alle 4 s, Tab-Markierung alle 20 s).

- **Überstunden und Freizeit** (Server + App): Stundenkonto, Spracheingabe, Anträge mit Freigabe in der
  App oder im Browser (`/freigabe`), E-Mail an Freigebende, Einzelrechte je Person, Excel. Regeln und
  Einrichtung des Postfachs: [ueberstunden.md](ueberstunden.md).
- **Urlaub** (Server + App): Konten, Anträge, Betriebsferien, Eintrag im Firmenkalender, verknüpft mit den Überstunden: [urlaub.md](urlaub.md).

- **ProMap**: Ablage und Abgleich für die iPad-App ProMap, alle sehen an, ändern nur mit dem Recht `canEditProMap`. Mappen
  mit Häkchen stehen in der Jokesch-App in der Projektliste oder im zugeordneten Projekt (`Views/ProMapView.swift`), siehe [promap.md](promap.md).
- **Neuigkeiten und Mitteilungen** (Server + App): Glocke, Zahl am App-Symbol, Apple Push, siehe
  [mitteilungen.md](mitteilungen.md).
- **Mac-Ansicht** (0.1.2): Auf dem Mac läuft die iPad-App mit eigener Aufteilung (`JKPlatform.isMac`, Bausteine in
  `ios/JokeschApp/Views/Mac/MacStyle.swift`): Seitenleiste, Liste neben dem Inhalt, Dateien aus dem Finder ablegen.
  Im iPad-Simulator mit dem Startargument `-mac-ansicht`. macOS verkleinert iPad-Apps, `JKMac.scale` gleicht das aus.
- **Daten auf dem Gerät** (0.1.3, `DeviceData.swift`): Beim Abmelden verschwindet alles außer den Einstellungen
  (zuletzt angesehene Kunden, Vorschauen, geöffnete Dateien, Offline-Stand). Ohne Kontakt zum Server ist der
  Offline-Stand nach 7 Tagen weg, die Anmeldung bleibt. Ausnahme: Lieferscheine, die noch nicht auf dem Server liegen,
  bleiben auf dem Gerät und erscheinen erst wieder, wenn sich dieselbe Person anmeldet (`DeliveryNoteStore`). Neue Ablagen dort eintragen; Anfragen immer über
  `AppConfig.session`, sonst speichert iOS Antworten selbst.
- **Eingaben und Hochladen**: Formulare bekommen `jkDiscardGuard` (fragt vor dem Verwerfen, `Views/FormGuard.swift`), nicht
  umkehrbare Schritte `jkQuestion`. Hochladen läuft über `Uploads` (`Views/Uploads.swift`), das gescheiterte Dateien nennt.
- **Nichts doppelt nach Verbindungsabbruch**: Die App schickt beim Anlegen eine feste `id` je Formular oder Nachricht mit,
  der Server legt damit nur einmal an (`server/src/repeats.ts`). Neue Formulare zum Anlegen genauso bauen.
- **App-Sperre** (0.1.3, `AppLock.swift`): Schalter unter Mehr, je Gerät, anfangs aus. Sperrt beim Start und nach einer
  Minute im Hintergrund mit einem eigenen Fenster über allem. Tests: `-test-sperre 1`, `-test-tage-offline 8`.
- **Sicherheit in der App** (0.1.2, `SecurityView.swift`, nur Admins): Zwei-Faktor einrichten, Code verlangen, gesperrte
  Adressen aufheben. Ablauf und Notfall: `docs/sicherheit.md`.
- **Kalender-Woche** zeigt nur 8 bis 20 Uhr (`TimelineLayout`), Termine davor und danach stehen am Rand. E-Mails öffnen
  Spark (`MailLinks`), ohne Spark die eingestellte Mail-App.
- **Teilen aus anderen Apps** (`ios/JokeschTeilen`): „Jokesch“ im Teilen-Menü von Fotos, Dateien, Mail usw. speichert
  bis zu 50 Dateien (je höchstens 500 MB) in einem Projektordner oder unter „Daten“. Eigene kleine Erweiterung mit
  eigenem Server-Zugang; die Anmeldung liest sie aus dem gemeinsamen Schlüsselbund.

**Noch nicht begonnen:**

- ggf. WebSocket statt Abfrage im offenen Chat
- Web-Version fürs Büro (`web/`, geplant als Phase 5)
- HIW-Anbindung (vom Inhaber vorerst zurückgestellt)
- Server-Betrieb auf Unraid (vom Inhaber auf später verschoben), danach Verteilung per TestFlight

## 4. Bauen und testen

### Server

```bash
cd server
npm install
export DATABASE_URL=postgres://localhost/jokesch STORAGE_DIR=/tmp/projekte \
       ADMIN_USERNAME=admin ADMIN_PASSWORD=start-passwort
npm run dev                  # Port 8080, Migrationen laufen automatisch
npm run typecheck            # vor jedem Commit
TEST_DATABASE_URL=postgres://localhost/jokesch_test npm test   # braucht PostgreSQL 16
```

Die GitHub-Action `.github/workflows/server.yml` führt Typecheck und Tests mit
PostgreSQL 16 bei jedem Push/PR auf `server/**` aus.

### iOS-App

```bash
cd ios
cp Config.example.xcconfig Config.xcconfig   # APP_SERVER_URL, DEVELOPMENT_TEAM eintragen
xcodegen                                     # erzeugt JokeschApp.xcodeproj (nicht einchecken)
open JokeschApp.xcodeproj
```

- iOS 17 als Mindestversion, Swift 5.10, Bundle-ID `de.jokesch.app`, iPhone und iPad.
- In `.xcconfig` beginnt `//` einen Kommentar, daher URLs als `https:/$()/…` schreiben.
- Gebaut und getestet wird auf dem Mac des Inhabers im iPhone-Simulator. Ein Cloud-Container
  kann die App nicht bauen; Server-Code lässt sich dort aber testen.

## 5. Design-Tokens (nach jokesch.de/2026)

| Token | Wert | Swift |
| --- | --- | --- |
| Hintergrund | `#0A0A0B` | `Color.jkBackground` |
| Hintergrund 2 | `#111114` | `Color.jkBackground2` |
| Fläche | Weiß 4 % / 7 % | `jkSurface`, `jkSurface2` |
| Linie | `rgba(255,255,255,.09)` | `Color.jkLine` |
| Text | `#F4F5F7` | `Color.jkText` |
| Gedämpft | `#8A8F98` | `Color.jkMuted` |
| Akzent (Jokesch-Blau) | `#429CDA` | `Color.jkBlue` |
| Schrift | Poppins: 300 Fließtext, 800 Überschriften | `JKFont.light` … `JKFont.heavy` |
| Radius | 20 (Karten), 16 (Eingabefelder) | `JKCard`, `JKInputField` |

Immer dunkles Erscheinungsbild. Logo: weißes SVG in `Assets.xcassets/Logo.imageset`.
Neue Farben oder Schriften nur in `Theme.swift` ergänzen, nicht in einzelnen Views.

## 6. Getroffene Entscheidungen

- **Keine OpenCloud** mehr: eigene Konten im App-Server, Dateien auf der Unraid-Freigabe,
  eigene Kunden-Links.
- **Komplett auf Unraid**, mit vorhandener PostgreSQL möglich, eigene Datenbank `jokesch`.
- **Kalender: Google Kalender** statt eigenem CalDAV-Server, und zwar **derselbe Kalender, den
  der HIW-Sync** auf dem HIW-Server nutzt (Entscheidung 21.12.2026). Kein Google-Login für Mitarbeiter.
- **Kunden bekommen kein App-Konto**, sondern Links auf einzelne Ordner.
- **Rollen:** Admin, Werkstattleiter (wie Admin, Funktionen einzeln abschaltbar, siehe README), Buchhaltung (Stunden- und Urlaubskonten), Projektleiter, Mitarbeiter. Mitarbeiter sehen nur Kunden ihrer Projekte.
- **Verteilung an Mitarbeiter per TestFlight**, Ablauf in [testflight.md](testflight.md).
- **Repository öffentlich** (Wunsch des Inhabers), daher strikt keine Geheimnisse einchecken.

## 7. Regeln für Änderungen

- Datenbank-Änderungen immer als **neue** Datei in `server/migrations/` (fortlaufend
  nummeriert), alte Migrationen nie ändern.
- Dateipfade aus Anfragen immer über `safeRelative`/`safeName` prüfen.
- Xcode-Projekt nicht einchecken, nur `ios/project.yml` ändern.
- Vor jedem Commit `npm run typecheck`; Server-Änderungen mit Tests absichern.
- Änderungen per Branch und Pull Request, Commit-Nachrichten auf Deutsch.
- Siehe auch [CLAUDE.md](../CLAUDE.md).

## 8. Offene Fragen

- Welche PostgreSQL-Version läuft im vorhandenen Docker auf dem Unraid-Server (mindestens 13,
  empfohlen 16)?
- HIW-Anbindung: Welche Schnittstelle bzw. welcher Datenzugang ist möglich (Kundendaten,
  HIW-Kalender)? Erkenntnisse aus dem Projekt „HIW BIG BANG“ bitte hier oder in einer eigenen
  Datei `docs/hiw.md` festhalten, ohne echte Kundendaten.
- Chat: WebSocket direkt im App-Server oder Polling als erster Schritt? Push über APNs braucht
  einen Schlüssel aus dem Apple-Entwicklerkonto (nie ins Repo).
- Wann zieht der Server auf Unraid um (Voraussetzung für TestFlight)?
