# Anfragen von der Website

## Plan der Architektenseite

Auf der Architektenseite der Website laden Besucher einen Grundriss hoch und markieren, wo Musik, Bild, WLAN oder
Steuerung hinsollen. Der App-Server speichert den Plan und meldet ihn per E-Mail.

- **Ablage:** `Daten/Website-Anfragen/<Datum Uhrzeit Büro>/` mit `Plan.pdf|jpg|png`, `Plan mit Markierungen.jpg` (nur bei
  Bildern) und `Angaben.txt`. Der Ordner ist auch in der App unter *Daten* zu sehen, also für alle angemeldeten Mitarbeiter.
- **E-Mail:** an `WEBSITE_MAIL_TO`, über das Postfach der App (`SMTP_…`, siehe [ueberstunden.md](ueberstunden.md)). Bis 10 MB
  hängen die Dateien an. Scheitert der Versand, bleibt der Plan gespeichert und der Fehler steht im Protokoll.

## Audioplaner und Bedarfsanalyse

Die Fragen stehen in Kirby und lassen sich dort ändern; der Server nimmt Fragen und Antworten so an, wie sie kommen
(`POST /api/website/anfrage`). Ablage und E-Mail wie oben, der Ordner heißt `<Datum Uhrzeit Formular Firma oder Name>` und enthält:

- `<Formular>.pdf`: Übersicht aller Antworten, vom Browser erstellt
- die Unterlagen des Kunden: höchstens 5 Dateien, je 25 MB, zusammen 40 MB, nur PDF, JPG, PNG, WebP und ZIP
- `Angaben.txt`

Gelöscht wird nichts automatisch. Laut Datenschutzerklärung müssen Anfragen ohne Auftrag nach sechs Monaten weg, das geschieht von Hand.

## Einschalten

In `.env` `WEBSITE_MAIL_TO` eintragen und den Server neu starten. Ohne den Eintrag nimmt der Server nichts an.
Senden dürfen nur `https://jokesch.de` und `https://www.jokesch.de`, änderbar mit `WEBSITE_ORIGINS` (mit Komma getrennt).

## Schutz

`POST /api/website/plan` und `/anfrage` sind ohne Anmeldung erreichbar. Deshalb: begrenzte Größe (Plan höchstens 20 MB, nur PDF, JPG
und PNG), Dateityp am Inhalt geprüft und Endung danach vergeben, für beide zusammen 5 Anfragen je Adresse und 40 insgesamt pro Stunde, höchstens drei gleichzeitig, unsichtbares Feld gegen Spam.
