# HIW-Anbindung – Erkenntnisse aus dem Projekt „HIW BIG BANG“

Stand: 21.12.2026. Ergebnis der Analyse auf einem Testsystem mit anonymisierter HIW-Datenbank.
Diese Datei enthält bewusst **keine** Kundendaten, Server-Namen, Kalender-IDs oder Zugangsdaten.
Die ausführliche Projektdoku (mit Pfaden und Betriebsdetails) liegt intern auf dem Firmen-Netzlaufwerk.

## 1. Kurzfassung

| Frage | Antwort |
| --- | --- |
| Gibt es eine HIW-Schnittstelle? | Ja, aber keine fertige REST-API für Fremd-Apps. Zugang über **SQL Server** (Datenbank von HIW Rendite) und eine eigene Zwischen-Datenbank `HIW_AI` mit Views und Prozeduren. HIW hat außerdem eine interne GraphQL-API („RenditeAPI“), für die aber Doku und ein technischer Benutzer vom Hersteller nötig wären. |
| Kalender | **Läuft bereits:** Ein Dienst synchronisiert den HIW-Terminkalender alle 2 Minuten in beide Richtungen mit einem Google-Kalender. Die App bekommt HIW-Termine also über Google, ohne direkten HIW-Zugriff. |
| Kundendaten | Lesend über die View `hiw.v_kunden` möglich (Name, Firma, Adresse, Kontakt). |
| Schreiben nach HIW | Nur über eigene, geprüfte Prozeduren in `HIW_AI` (z. B. Termine). **Nie** direkt in HIW-Tabellen schreiben, nie Buchungen/Zahlungen/Belege. |

## 2. Kalender (empfohlener erster Schritt)

- HIW-Termine stehen in der HIW-Datenbank (`terminen` + Zuordnungen zu Mitarbeitern und Kunden).
- Der Sync-Dienst `gcal_sync` (Python) gleicht sie mit einem Google-Kalender ab:
  - Titel = Betreff, mit vorangestelltem `[Unterkategorie] ` (in HIW faktisch die Mitarbeiterfarbe).
  - Beschreibung = Kopfzeilen `Kunde: …` / `Ort: …`, Trennzeile `---`, darunter die HIW-Notiz.
  - Farbe = nächstliegende der 11 Google-Farben zur HIW-Kategoriefarbe.
  - `extendedProperties.private.hiw_nr` = HIW-Terminnummer.
  - Neue Termine in Google werden in HIW angelegt (Standard-Kategorie und -Mitarbeiter, damit sie
    im HIW-Kalender sichtbar sind).
  - Konflikte: die neuere Änderung gewinnt.
- **Für die App heißt das:** Die geplante Google-Kalender-Anbindung (Kalender „Firma“) kann den
  HIW-Kalender einfach als weiteren Google-Kalender lesen. Wer in der App einen Termin im
  HIW-Kalender anlegt, landet nach spätestens 2 Minuten in HIW.
- Offene Entscheidung: Soll der „Firma“-Kalender **derselbe** wie der HIW-Kalender sein oder ein
  eigener? Empfehlung: getrennt lassen. HIW-Kalender = Kundentermine aus der Warenwirtschaft,
  „Firma“ = interne Termine.
- Grenzen: Serien kommen als Einzeltermine, Google-Teilnehmer und Erinnerungen gehen nicht nach HIW.

## 3. Kundendaten und Offene Posten (lesend)

Vorhandene Views in der Datenbank `HIW_AI` (Schema `hiw`):

| View | Inhalt |
| --- | --- |
| `hiw.v_kunden` | kundnr, Name, Firma, Adresse, Kontakt, Kreditlimit, Sperren |
| `hiw.v_lieferanten` | Lieferanten-Stamm |
| `hiw.v_termine` | Termine flach mit Kategorie, Farbe, Mitarbeitern, Kunden |
| `hiw.v_debitoren_op` / `hiw.v_kreditoren_op` | offene Posten (gleiche Logik wie die HIW-Listen) |
| `hiw.v_personal`, `hiw.v_termin_kategorien` | Mitarbeiter, Kategorien mit Farben |

Möglicher Weg für den App-Server (Node/Fastify):

1. **Variante A – direkt SQL:** Paket `mssql` (tedious), eigenes SQL-Login **nur mit Leserecht auf
   `HIW_AI`**, Verbindung nur aus dem Firmennetz bzw. über VPN. Einfach, aber der App-Server
   braucht Netzzugriff auf den SQL Server.
2. **Variante B – kleine HIW-API auf dem Warenwirtschafts-Server:** Dort gibt es bereits einen
   Prototyp („HIW-Cockpit“, Python/FastAPI) mit Endpunkten wie `GET /api/kunden?q=…`,
   `GET /api/termine?von=…&bis=…`, `POST /api/termine`. Er hat **noch keine Anmeldung** und lauscht
   nur lokal. Vor einer Nutzung durch die App: Token-Anmeldung, HTTPS, Freigabe nur für den
   App-Server.

Empfehlung: Variante B, damit HIW-Logik (Nummernvergabe, Prüfungen, Protokoll) an einer Stelle
bleibt und der App-Server keine SQL-Rechte auf die Warenwirtschaft braucht.

Idee für die App: Kunden in der App mit einer optionalen **HIW-Kundennummer** verknüpfen
(neue Migration, z. B. Spalte `hiw_kundnr`), Adresse/Kontakt bei Bedarf aus HIW übernehmen.

## 4. Regeln für jeden HIW-Zugriff

- Schreiben nur über Prozeduren in `HIW_AI` (`termin_anlegen`, `termin_aendern`, `termin_loeschen`);
  jede Schreibaktion wird in `HIW_AI.dbo.ai_protokoll` protokolliert.
- Nummern nur über die HIW-Prozedur `MakeNumber`, nie `MAX(nr)+1`.
- Keine Buchungen, Zahlungen, Mahnläufe, Rechnungen per SQL (GoBD/Fibu). Dafür nur HIW selbst
  oder später die offizielle RenditeAPI nach Abstimmung mit dem Hersteller.
- Die HIW-Oberfläche wird nicht ferngesteuert (in Tests unzuverlässig).
- Keine echten HIW-Daten in dieses öffentliche Repository, auch nicht in Tests oder Demo-Daten.

## 5. Offene Punkte

- Entscheidung Variante A oder B (Abschnitt 3) und wer die HIW-API betreibt.
- Anmeldung für die HIW-API (Token pro App-Server) und Rechte je Rolle (z. B. Offene Posten nur Admin).
- Netzweg vom Unraid-Server zum Warenwirtschafts-Server (gleiches LAN oder VPN).
- Ob „Firma“-Kalender und HIW-Kalender getrennt bleiben (Empfehlung: ja).
