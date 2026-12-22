# Hinweise für die Arbeit an diesem Repository

- Sprache der Oberfläche, Fehlermeldungen und Doku: Deutsch.
- Server: `cd server && npm test` braucht `TEST_DATABASE_URL` (PostgreSQL 16). `npm run typecheck` vor jedem Commit.
- Keine OpenCloud mehr: Anmeldung (`server/src/auth.ts`, Passwörter mit scrypt) und Projektordner (`server/src/storage.ts`, Unraid-Freigabe) macht der Server selbst. Dateipfade immer über `safeRelative`/`safeName` prüfen; Zugriffe auf Dateien laufen über `Storage`, das vorhandene Namen (Netzlaufwerk) unverändert lässt.
- Neue Datenbank-Änderungen als neue Datei in `server/migrations/` (fortlaufend nummeriert), nie alte ändern.
- iOS: Xcode-Projekt nicht einchecken, es wird mit XcodeGen aus `ios/project.yml` erzeugt.
- Design-Werte (Farben, Poppins, Radius 20) stehen in `ios/JokeschApp/Theme/Theme.swift`.
