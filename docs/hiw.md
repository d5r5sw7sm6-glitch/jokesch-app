# HIW-Anbindung

HIW ist die Warenwirtschaft. Sie läuft auf einem Windows-Server mit Microsoft SQL Server.
Die App ändert in HIW nichts direkt; Termine kommen über den bestehenden Google-Kalender-Abgleich nach HIW.

## Kundensuche beim Anlegen eines Termins

- Der App-Server liest Kunden **nur lesend** aus der HIW-Datenbank (`rendite`, Tabelle `dbo.KUNDSTAMM`).
- Verwendete Spalten: `KUNDNR`, `NAME`, `VORNAME`, `FIRMA`, `strasse`, `PLZ`, `ort`, `TELEFON1`, `TELEFON2`, `MOBILTEL`, `EMAIL`
  (char-Felder werden mit `RTRIM` gekürzt). Keine Kreditlimits, Zahlungsbedingungen oder Sperren.
- Suche: jedes Wort muss vorkommen; eine reine Zahl findet auch die Kundennummer.
  Suche in Name, Vorname, Firma, Straße, Ort, PLZ, bei Zahlen ab 5 Ziffern auch Telefon (Trennzeichen, +49 und 0049 angeglichen); Wörter durch Leerzeichen oder Komma getrennt. Höchstens 300 Treffer (der Server liefert einen mehr, dann zeigt die App „mehr Treffer“), sortiert nach Treffergüte (Nachname genau, beginnt mit …, Wortanfang, enthalten), `LOCK_TIMEOUT` 3 s, nur Parameter im SQL.
- Route: `GET /api/hiw/customers?q=…` (angemeldet, ab 2 Zeichen). Ohne Einrichtung antwortet sie mit 503.

### Einrichtung

1. Im SQL Server von HIW ein eigenes SQL-Konto anlegen, das in `rendite` nur `SELECT` auf die oben genannten
   Spalten von `dbo.KUNDSTAMM` hat (nur mit Freigabe, vorher Sicherung und Protokoll).
   Ein Recht nur auf eine View in `HIW_AI` reicht nicht (verschiedene Datenbank-Besitzer).
2. Passwort des Kontos als Datei `hiw_sql_password` in `SECRETS_DIR` ablegen (nie ins Git, nie in den Chat).
3. In `.env`: `HIW_SQL_HOST` (Adresse des HIW-Servers im LAN) und `HIW_SQL_USER`. Port 1433, Datenbank `rendite` sind Standard.
4. Server neu bauen und starten. Im Log steht dann „HIW-Kundensuche eingerichtet“.

### Zertifikat des HIW-Servers

Die Verbindung ist immer verschlüsselt. Liegt neben der Passwortdatei `hiw_sql_cert.pem` (das Zertifikat ohne privaten
Schlüssel), nimmt der App-Server nur genau dieses Zertifikat an. Im Log steht dann „Zertifikat wird geprüft“.
Ohne die Datei vertraut er jedem Zertifikat.

SQL Server stellt sich ohne festes Zertifikat bei jedem Start ein neues aus. Deshalb zuerst auf dem HIW-Server
(nur mit Freigabe, der Datenbankdienst muss einmal neu starten):

1. Selbst ausgestelltes Zertifikat mit langer Laufzeit im Speicher des Computers anlegen, dem Dienstkonto des
   SQL Servers Leserecht auf den privaten Schlüssel geben.
2. Fingerabdruck in der Registry der SQL-Instanz eintragen (`…\MSSQLServer\SuperSocketNetLib`, Wert `Certificate`,
   kleingeschrieben). Den alten Wert vorher notieren; ihn zurückzusetzen und den Dienst neu zu starten, ist der Rückweg.
3. Dienst neu starten, HIW und Kalender-Abgleich prüfen.
4. Zertifikat als PEM nach `SECRETS_DIR/hiw_sql_cert.pem` kopieren, App-Server neu starten, Kundensuche prüfen.
   Klappt sie nicht: Datei umbenennen und neu starten, dann gilt der alte Zustand.

## Termine und Kunden in HIW

- Der Abgleich Google ↔ HIW (`gcal_sync.py` auf dem HIW-Server) läuft alle 2 Minuten in beide Richtungen.
- Neue Termine aus Google bekommen in HIW **keinen Kunden** zugeordnet; Titel, Ort und Beschreibung werden übernommen.
- `extendedProperties.private.hiw_nr` ist die HIW-**Terminnummer**. Die App darf sie bei neuen Terminen nie setzen,
  sonst übernimmt der Abgleich den Termin nicht.
- Vorsicht: Eine Beschreibung, die mit „Kunde: …“ beginnt und danach eine Zeile „---“ hat, wird beim Import ersetzt.
  Die App schreibt deshalb „HIW-Kunde 12345: Name“ und kein „---“.
- Kunde: Der Abgleich liest „HIW-Kunde 12345:“ aus der Beschreibung und verknüpft den Kunden in HIW (seit 22.12.2026).

## Farbe im HIW-Kalender je Benutzer

- In HIW hängt die Farbe eines Termins an der **Unterkategorie** (`terminen.KategorieNr` →
  `dbo.termin_kategoriendetail`: `nr`, `bez`, `farbe` als Zahl 0x00BBGGRR). Der zugeordnete Mitarbeiter bestimmt sie nicht.
- Der Admin legt in der App unter Mehr › Mitarbeiter › „Farbe im HIW-Kalender“ je Benutzer eine Unterkategorie fest
  (`PATCH /api/users/:id` mit `hiwKategorie`, `null` = keine). Nummer, Name und Farbe werden in `users` gespeichert.
- Neue Termine bekommen ohne Angabe automatisch die Farbe ihres Benutzers; im Formular lässt sie sich ändern
  (`hiwKategorie` in `POST`/`PATCH /api/calendar/events`, `null` = keine). Der App-Server schreibt dann
  - `extendedProperties.private.hiw_kategorie` = Nummer als Text (leer = keine), die übernimmt der Abgleich als `KategorieNr`,
  - „[Name] “ vor den Titel (wie bei Terminen aus HIW; der Abgleich entfernt es beim Import wieder),
  - die ähnlichste Google-Farbe als `colorId`.
- Termine aus HIW: Farbe nur in HIW ändern (die API antwortet sonst mit 400).
- Auswahlliste: `GET /api/hiw/categories` (nur Unterkategorien mit Namen, 10 Minuten zwischengespeichert).
  Das Lesekonto darf dafür nur `nr`, `bez`, `farbe` von `dbo.termin_kategoriendetail` lesen (kein `SELECT *`).

## Kunden-Reiter: Kontakt und Kartei

- Reiter „Kunden“ in der App: Suche wie beim Termin (`GET /api/hiw/customers?q=`), dann die Kundenseite.
  Die App liest nur, geändert wird in HIW.
- `GET /api/hiw/customers/:kundnr`: Name, Vorname, Firma, Straße (`strassenname`), Hausnummer (`hausnummer`), PLZ, Ort,
  Telefon 1/2, Mobil, E-Mail. `strasse` ist in HIW aus Straßenname und Hausnummer berechnet; bei manchen alten Kunden
  steht die Nummer noch im Straßennamen.
- `GET /api/hiw/customers/:kundnr/kartei?offset=0`: Kartei wie in HIW, neueste zuerst, 200 Positionen je Abruf
  (`more: true`, wenn es ältere gibt). Felder: `datum`, `fabrikat`, `bezeichnung` (Bezeichnung Verkauf, ohne das Fabrikat
  vorne), `menge` (Rückgaben negativ, Arbeitszeit mit Komma), `art` (R = Rechnung, L = Lieferschein).
- Quelle: `RECHBUCH.KUNDNR` → `VERKAUF` (über `RECHNR`; `ART`, `VDATUM`, `FABRIKAT`, `MENGE`) → `VERKAUFINFO`
  (über `RECHNR` + `NR`; `BEZ`). Ein Lieferschein, der schon abgerechnet ist (Verweis in `VERKAUFREF` von einer
  Rechnungsposition), erscheint nur einmal, als Rechnung.
- Das Lesekonto darf dafür nur diese Spalten lesen: `KUNDSTAMM` (`strassenname`, `hausnummer`), `RECHBUCH` (`RECHNR`,
  `KUNDNR`), `VERKAUF` (`RECHNR`, `NR`, `ART`, `VDATUM`, `FABRIKAT`, `MENGE`), `VERKAUFINFO` (`RECHNR`, `NR`, `BEZ`),
  `VERKAUFREF` (`RECHNR`, `NR`, `REFRECHNR`, `REFNR`). Keine Preise, keine Schreibrechte.

## Offene Aufträge

- Kundenseite: Abschnitt „Offene Aufträge“ über der Kartei (`GET /api/hiw/customers/:kundnr/auftraege`).
- Termin: „Offenen Auftrag suchen“ (`GET /api/hiw/auftraege?q=`, höchstens 100 Aufträge, ohne Suchwort die neuesten). Jedes Wort
  muss im Auftrag vorkommen: Auftrags- oder Kundennummer, Name, Anschrift, Fabrikat oder Bezeichnung. Die App trägt
  Kunde, Adresse und die offenen Positionen in den Termin ein. Der Server merkt sich die Liste eine Minute.
- Auftrag = `VERKAUF.ART = 'U'` (Angebote sind `A` und erscheinen nicht). Offen = Eintrag in `verkaufberechnet` mit
  `btyp = 1` und `bmengeist0 = 0`; `bmenge` ist die Restmenge. HIW verrechnet darin Teillieferungen, Teilrechnungen und
  „manuell erledigt“ selbst. Werkstattaufträge (`RAUFTRAG`) sind nicht enthalten.
- In HIW stehen viele sehr alte Aufträge noch auf offen. Die App zeigt zuerst die seit Beginn des Vorjahres,
  ältere auf Antippen, in der Suche darunter.
- Das Lesekonto braucht dafür zusätzlich: `verkaufberechnet` (`rechnr`, `nr`, `btyp`, `bmenge`, `bmengeist0`) und
  `RECHBUCH` (`rechnr2`). Fehlen die Rechte, meldet die App „gerade nicht abrufbar“, alles andere funktioniert weiter.

- Der Lieferschein auf dem iPad übernimmt Positionen aus offenen Aufträgen (docs/lieferscheine.md). `pos` ist die Position
  in HIW (`VERKAUF.NR`), `einheit` ist „m“ bei bekannter Meterware, HIW selbst kennzeichnet sie nicht.
- Vorschläge für den Lieferschein: die meistverkauften Artikel der letzten zwei Jahre aus `VERKAUF` und `VERKAUFINFO`, ohne
  das Fabrikat „Jokesch“ (Arbeitszeit, Pauschalen), „SONSTIGE“ und leeres Fabrikat. Der Server liest sie zweimal am Tag.

## Kundenstufen Gold, Silber, Bronze

- Grenzen nach Brutto-Umsatz der letzten 10 Jahre (rollierend): Gold ab 100.000 €, Silber ab 30.000 €, Bronze ab
  10.000 €. Es zählen nur Rechnungen (`RECHBUCH`, Belegart R, Gutschriften ziehen ab), keine Angebote oder Aufträge.
- Gerechnet wird nachts auf dem HIW-Server. Das Ergebnis steht in `HIW_AI.hiw.kunden_stufe` (`kundnr`, `stufe`:
  1 Bronze, 2 Silber, 3 Gold; Kunden ohne Stufe fehlen). Das Lesekonto darf nur diese Tabelle lesen und bekommt
  weiterhin keine Beträge.
- Die API liefert `stufe` (`gold`, `silber`, `bronze` oder `null`) in der Suche und auf der Kundenseite;
  `GET /api/hiw/customers/stufen?nr=1,2,3` frischt „Zuletzt angesehen“ auf. Der Server merkt sich die Stufen 10 Minuten.
  Fehlt die Tabelle, bleibt `stufe` leer und alles andere funktioniert weiter.
