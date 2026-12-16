# Hinweise für die Arbeit an diesem Repository

- Sprache der Oberfläche, Fehlermeldungen und Doku: Deutsch.
- Server: `cd server && npm test` braucht `TEST_DATABASE_URL` (PostgreSQL 16). `npm run typecheck` vor jedem Commit.
- OpenCloud wird nur über `server/src/opencloud.ts` angesprochen; Tests nutzen `test/fake-opencloud.ts`.
- Neue Datenbank-Änderungen als neue Datei in `server/migrations/` (fortlaufend nummeriert), nie alte ändern.
- iOS: Xcode-Projekt nicht einchecken, es wird mit XcodeGen aus `ios/project.yml` erzeugt.
- Design-Werte (Farben, Poppins, Radius 20) stehen in `ios/JokeschApp/Theme/Theme.swift`.
