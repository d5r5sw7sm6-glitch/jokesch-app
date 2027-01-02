# Hinweise für die Arbeit an diesem Repository

- Sprache der Oberfläche, Fehlermeldungen und Doku: Deutsch.
- Server: `cd server && npm test` braucht `TEST_DATABASE_URL` (PostgreSQL 16). `npm run typecheck` vor jedem Commit.
- Keine OpenCloud mehr: Anmeldung (`server/src/auth.ts`, Passwörter mit scrypt) und Projektordner (`server/src/storage.ts`, Unraid-Freigabe) macht der Server selbst. Dateipfade immer über `safeRelative`/`safeName` prüfen; Zugriffe auf Dateien laufen über `Storage`, das vorhandene Namen (Netzlaufwerk) unverändert lässt.
- Neue Datenbank-Änderungen als neue Datei in `server/migrations/` (fortlaufend nummeriert), nie alte ändern.
- iOS: Xcode-Projekt nicht einchecken, es wird mit XcodeGen aus `ios/project.yml` erzeugt.
- Design-Werte (Farben, Poppins, Radius 20) stehen in `ios/JokeschApp/Theme/Theme.swift`.

## Speicherplatz auf dem Mac (verbindlich)

- **Arbeitskopien:** Keine Projektkopien als ZIP oder Ordner anlegen
  (`jokesch-app-v12`, `-pr42b` usw.). Für parallele Stände `git worktree`
  unter `~/Developer/jokesch-worktrees/<branch>` nutzen, höchstens 3 gleichzeitig.
  Nach dem Merge mit `git worktree remove` entfernen, nie mit `--force`.
- **Build-Ordner:** Für Builds und Tests immer
  `-derivedDataPath ~/Developer/_jokesch-build/dd` angeben, nie einen eigenen
  Ordner pro Lauf. Nur ein Build gleichzeitig: Läuft schon einer, warten.
- **Simulatoren:** Nur „Jokesch iPhone“ und „Jokesch iPad“ verwenden. Fehlt einer,
  einmalig anlegen. Keine weiteren pro Aufgabe erstellen. Nach dem Test
  mit `xcrun simctl shutdown` beenden.
- **Testprotokolle:** `.xcresult` nur unter `~/Developer/_jokesch-build/ergebnisse`
  ablegen. Nach der Auswertung löschen, bei Fehlschlägen nur das letzte behalten.
  Benötigte Screenshots vorher exportieren.
- **TestFlight:** Pakete und Archive in `ios/build/testflight-*` nie automatisch
  löschen. Sie werden für Absturzberichte gebraucht. `ios/testflight.sh` nur im
  Hauptordner ausführen, nie in einem Worktree: `git worktree remove` löscht
  ignorierte Dateien wie `ios/build/` ohne Warnung. Liegen dort doch Archive,
  vorher in `ios/build/` des Hauptordners verschieben.
- **Vor jedem Build:** Freien Platz mit `df -h ~` prüfen. Unter 30 GB nicht bauen,
  sondern melden, was am meisten belegt.
- **Am Ende jeder Aufgabe:** Selbst erzeugte Zwischendateien löschen und kurz nennen,
  was liegen bleibt. Nie löschen: nicht committete Änderungen, nicht gepushte
  Commits und Dateien aus anderen Aufgaben.
