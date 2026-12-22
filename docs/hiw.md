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

Die Verbindung fordert Verschlüsselung an und vertraut dem selbst ausgestellten Zertifikat des Servers im LAN.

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
