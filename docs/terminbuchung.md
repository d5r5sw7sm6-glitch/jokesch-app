# Online-Terminbuchung

Kunden buchen auf der Website selbst einen Beratungstermin. Der App-Server berechnet die freien Zeiten aus dem Firmenkalender
([google-kalender.md](google-kalender.md)), trägt die Buchung dort ein und schickt die Bestätigung. Von dort kommt der Termin
über den Abgleich auch nach HIW. Das Tool ersetzt Calenso.

## Wann eine Zeit frei ist

Eine Zeit wird angeboten, wenn **mindestens einer** der Mitarbeiter frei ist, die das Angebot machen. Der Termin geht an den,
der an dem Tag am wenigsten vorhat. Es gilt:

- Belegt ist ein Mitarbeiter durch Termine mit seiner **HIW-Farbe** oder „[Name]“ im Titel, sonst durch Termine, die er selbst in
  der App angelegt hat. Ganztägige Termine sperren den ganzen Tag.
- Termine mit Uhrzeit, denen kein Mitarbeiter zugeordnet ist, sperren die Zeit für alle (abschaltbar). Ganztägige sperren dann nicht.
- Wer nur in der Notiz eines HIW-Termins unter „Mitarbeiter“ steht, gilt nicht als belegt.
- **Abwesenheiten** je Mitarbeiter trägt die Verwaltung ein, für ganze Tage oder bestimmte Uhrzeiten. Genehmigter Urlaub aus der App
  sperrt von selbst: halbe Tage bis oder ab 13 Uhr, einzelne freie Stunden den ganzen Tag.
- Feiertage in NRW und Betriebsferien aus der App sind gesperrt.
- Private Kalender außerhalb des Firmenkalenders sieht der Server nicht.
- Wer keine HIW-Farbe hat, ist nicht buchbar, weil sich seine Termine nicht erkennen lassen.

Beim Buchen lädt der Server den Kalender noch einmal frisch, und Buchungen laufen nacheinander. So bekommt eine Zeit nur einer.

## Verwaltung

`https://<App-Server>/terminbuchung`, Anmeldung mit dem App-Konto. Zugriff haben Admins und Werkstattleiter mit dem Recht
„Alle Termine ändern“.

- **Ein- und Ausschalten.** Ausgeschaltet zeigt die Website ihr Anfrageformular.
- **Mitarbeiter:** Name für Kunden (steht dort als „Ihr Fachplaner“, also Vor- und Nachname), je Wochentag vormittags, nachmittags und abends mit Uhrzeit, dazu die Angebote und
  die Orte, an denen er Termine übernimmt. Wer nur im Haus arbeitet, bekommt so keine Termine beim Kunden, auch wenn das Angebot sie zulässt.
- **Angebote:** Text, Dauer, Wege (Showroom, vor Ort, Telefon, Videokonferenz; der Kunde wählt zuerst das Angebot, dann den Weg), Abstand davor und danach (z. B. Anfahrt), Tageszeiten. Unten stehen die freien Zeiten im
  Moment samt Mitarbeiter. Damit lässt sich vor dem Einschalten prüfen, ob die Belegung stimmt.
  Die Wege aller Angebote lassen sich auf der Startseite der Verwaltung zusammen ankreuzen. Den Link zur Videokonferenz
  schickt der Mitarbeiter dem Kunden vor dem Termin selbst.
- **Gruppe** je Angebot: Überschrift in der Liste auf der Website. Angebote derselben Gruppe stehen dort zusammen.
- **Rückfragen** je Angebot: je Zeile „Frage | Antwort | Antwort“, ohne Antworten schreibt der Kunde frei. Alle Rückfragen sind freiwillig.
  Die Antworten stehen im Kalendereintrag, in der E-Mail an uns und bei der Buchung.
- **Rund um den Termin**, je Ort einstellbar: Fotos und Pläne mitschicken (Ablage unter „Daten/Website-Anfragen“, dazu als Anhang an uns),
  Erinnerung 24 Stunden vorher, Hinweise zu Anfahrt und Vorbereitung in Bestätigung und Erinnerung, Bitte um eine Bewertung am Tag danach.
- **Regeln:** Tage im Voraus (21), Vorlauf (14 Stunden), Absagefrist (1 Stunde), Abstand der Zeiten (60 Minuten), Empfänger
  für Meldungen.
- **Abends auf Anfrage:** Tage und Uhrzeiten (Mo bis Fr, 18 bis 20 Uhr), zu denen Kunden einen Termin nur anfragen können.
  Offene Anfragen stehen oben. „Zusagen“ legt den Termin an und schickt die Bestätigung, „Ablehnen“ schickt eine Absage.
- **Gebuchte Termine:** ansehen und absagen, der Kunde bekommt eine E-Mail.

Verschiebt oder löscht das Büro einen Termin im Kalender, erfährt der Kunde das nicht von selbst. Der Absage-Link zeigt
aber die neue Zeit.

## Einschalten

1. Migration `015_terminbuchung.sql` läuft beim Start, danach ist die Buchung noch aus.
2. In `.env` müssen `PUBLIC_URL` (Link zum Absagen) und das Postfach (`SMTP_…`) stehen. `WEBSITE_ORIGINS` nennt die Seiten,
   die buchen dürfen; für die Testwebsite dort zusätzlich `https://jokesch.net,https://www.jokesch.net` eintragen.
3. Unter `/terminbuchung` Mitarbeiter mit Zeitfenstern anlegen, freie Zeiten prüfen, einschalten.

## Schnittstelle für die Website

Ohne Anmeldung, nur für Seiten aus `WEBSITE_ORIGINS`.

| Methode | Pfad | |
|---|---|---|
| GET | `/api/website/termine` | buchbare Angebote mit `orte`, `fragen` und `gruppe`; `dateien` und `bewertung` nennen die Orte dafür; leere Liste = Anfrageformular zeigen |
| GET | `/api/website/termine/frei?angebot=<ID>&ort=<Ort>` | freie Zeiten (`zeiten`) und Abendzeiten zum Anfragen (`anfragen`), ohne Namen |
| POST | `/api/website/termine` | bucht: `angebot`, `beginn`, `name`, `email`, `telefon`, `adresse` (Pflicht vor Ort), `nachricht`, `antworten`, `dateien` (Base64), `bewertung` (Einwilligung); mit `anfrage: true` nur angefragt |
| GET, POST | `/termin/<Token>`, `/termin/<Token>/absagen` | Seite für den Kunden; erst der Knopf sagt ab |

## Schutz und Datenschutz

- Je Anschluss höchstens 8 Buchungsversuche und 200 Abfragen in der Stunde und 5 Buchungen am Tag, insgesamt 20 Buchungen und Anfragen in 24 Stunden, je E-Mail-Adresse drei offene Termine, unsichtbares Feld gegen Spam.
- Gespeichert werden nur Name, E-Mail, Telefon, bei Terminen vor Ort die Adresse und was der Kunde freiwillig angibt (Nachricht, Antworten, Dateien). 90 Tage nach dem
  Termin löscht der Server sie. Der Eintrag im Firmenkalender und in HIW bleibt davon unberührt,
  ebenso die mitgeschickten Dateien; sie löscht das Büro selbst.
- Um eine Bewertung bittet der Server nur Kunden, die bei der Buchung zugestimmt haben, und nur einmal. Ohne Link in der Verwaltung ist das aus.
- Den Absage-Link speichert der Server nur als Prüfsumme.
