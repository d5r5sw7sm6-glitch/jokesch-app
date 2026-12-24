# ProMap: Ablage und Abgleich

ProMap ist die iPad-App für Projektmappen. Die Mappen liegen auf dem iPad, der App-Server gleicht sie ab und bewahrt sie
auf. Code: `server/src/promap.ts` (Ablage), `server/src/routes/promap.ts` (Routen), Tests: `server/test/promap.test.ts`.

## Rechte

- Ansehen: alle angemeldeten Benutzer. Anlegen, ändern, löschen: nur Konten mit `canEditProMap`. **Admins haben es
  nicht automatisch.** Der Server prüft das bei jeder Anfrage.
- Vergeben und entziehen kann es nur, wer es selbst hat: `PATCH /users/:id` mit `canEditProMap`. Das Passwort eines
  solchen Kontos kann ein Admin ohne das Recht nicht neu setzen, sonst könnte er sich damit anmelden.
- Das erste Konto wird einmal auf dem Server eingetragen:
  `UPDATE users SET can_edit_promap = true WHERE lower(username) = lower('<benutzername>');`

## Routen (unter `/api`, `Authorization: Bearer <Token>`)

| Methode | Pfad | Antwort |
| --- | --- | --- |
| GET | `/promap/me` | `{ canEdit }` |
| GET | `/promap/journals` | Liste mit dem Inhalt aller `mappe.json` |
| GET | `/promap/changes?since=<ISO-Zeit>` | `{ now, files: [{ path, size, modified, sha256, deleted }] }` |
| GET | `/promap/files/content?path=…` | Datei |
| PUT | `/promap/files?path=…` | `{ path, size, modified, sha256, deleted }` |
| DELETE | `/promap/files?path=…` | `{ ok: true }`, auch wenn die Datei schon fehlt |
| DELETE | `/promap/journals/:id` | `{ ok: true }`, auch wenn die Mappe schon fehlt |

- **Pfade:** `<Mappe>/mappe.json` und `<Mappe>/seiten/<Seite>/` mit `seite.json`, `zeichnung.pkdrawing`, `vorschau.png`,
  `erkannt.txt` oder `fotos/<name>.jpg|jpeg|png` (Name: Buchstaben, Ziffern, `-`, `_`). Alles andere: 400. UUIDs schreibt der Server groß.
- **PUT:** Rohdaten als `application/octet-stream`, höchstens 25 MB (sonst 413). `mappe.json` muss gültiges JSON sein.
  `If-Match: <sha256>` schützt vor dem Überschreiben: Passt die Prüfsumme nicht, kommt 409 mit
  `{ error, sha256 }` (`sha256` ist die aktuelle Fassung, `null` = gibt es nicht), und die Datei bleibt unverändert. Liegt
  genau dieser Inhalt schon dort, ist die Antwort 200. Ein Versuch lässt sich also gefahrlos wiederholen.
- **changes:** `modified` ist die Zeit des Servers, nicht die des iPads. `now` beim nächsten Mal als `since` senden. Es liegt
  5 Sekunden zurück, deshalb können Dateien doppelt vorkommen; `sha256` zeigt, ob etwas zu tun ist. Ohne `since` kommen
  alle vorhandenen Dateien, ohne gelöschte. Das `+` einer Zeitzone in der Adresse als `%2B` schreiben.

## Ablage

Ordner `ProMap` auf oberster Ebene der Freigabe. Die Tabelle `promap_files` führt Größe, Prüfsumme und Zeitpunkt.

- `_Papierkorb/<Tag>/…`: gelöschte Mappen und einzelne Dateien.
- `_Alte Fassungen/<Tag>/…`: je Datei und Tag der Stand vor der ersten Änderung, ohne `vorschau.png` und `erkannt.txt`.
- Beides wird nach 30 Tagen endgültig gelöscht (`PROMAP_KEEP_DAYS`).
- Der Ordner hat die Rechte `0700`, damit niemand über das Netzlaufwerk an den Rechten und der Tabelle vorbei ändert.
  „New Permissions“ von Unraid hebt das auf; der Server setzt es beim nächsten Start wieder.
- **Zurückholen:** Dateien nicht von Hand in den Ordner kopieren, der Server kennt sie sonst nicht. Aus dem
  Papierkorb per `PUT` wieder hochladen.
