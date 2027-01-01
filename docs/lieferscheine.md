# Lieferscheine auf iPad und iPhone

Mitarbeiter füllen den Lieferschein beim Kunden in fünf Schritten aus (Kunde, Zeit, Arbeiten, Produkte, Abgleich).
Der Kunde unterschreibt, das PDF liegt danach auf dem Server und geht auf Wunsch per E-Mail raus.
Auf dem iPad gibt es dafür den Reiter „LS“, auf dem iPhone steht „Lieferscheine“ unter „Mehr“ (die Leiste fasst dort nur fünf Reiter).
Auf dem Mac fehlt die Funktion. Beide Geräte nutzen denselben Code: `NoteLayout.isPhone` ordnet alles untereinander an,
und der ganze Schritt scrollt statt nur der Liste.

## Ablauf und Regeln

- **Kunde:** aus dem heutigen Kalender, aus HIW oder frei eingetragen. In HIW wird nichts geschrieben.
- **Zeit:** Wer am selben Tag genau dieselbe Zeit hat, zählt als Team („5,5 Teamstunden“), sonst Einzel- oder Helferstunden.
  Wer Helfer ist, merkt sich das Gerät.
- **Produkte aus HIW:** Bei Kunden aus HIW stehen die offenen Aufträge zur Auswahl, sonst lässt sich ein Auftrag suchen.
  Positionen kommen ganz oder teilweise auf den Lieferschein, die Auftragsnummer steht dann im PDF. In HIW bleibt der
  Auftrag offen, bis das Büro dort bucht. Die App zeigt, was schon auf einem Lieferschein steht, und zieht es von der
  vorgeschlagenen Menge ab, soweit HIW es noch nicht abgezogen hat.
  Arbeitszeit und Pauschalen aus dem Auftrag kommen ohne Menge zu den Arbeiten.
- **Vorschläge:** Produkte und Arbeiten von abgeschlossenen Lieferscheinen der letzten zwei Jahre, Häufiges und Neues zuerst.
  Eigene kommen immer, die der Kollegen erst ab zwei Lieferscheinen. Dahinter stehen die meistverkauften Artikel aus HIW.
- **Entwürfe** liegen sofort auf dem Gerät und kurz danach auf dem Server, nur für den Ersteller sichtbar.
  Ohne Netz geht alles bis zum Abgleich; für die Nummer und das Abschließen braucht das Gerät Verbindung zum Server.
  Ein Entwurf lässt sich auf dem iPhone beginnen und auf dem iPad fortsetzen: Beim Öffnen der Übersicht holt die App den neueren Stand.
  Wird derselbe Entwurf ohne Netz auf zwei Geräten geändert, gilt der zuletzt übertragene.
  Was noch nicht auf dem Server liegt, bleibt auch nach dem Abmelden auf dem Gerät und erscheint wieder, sobald sich dieselbe
  Person anmeldet. Übertragen wird beim Start, bei der Rückkehr in die App und sobald das Netz wieder da ist.
- **Nummer:** `LS-Jahr-laufende Nummer`, vergibt der Server beim Abgleich. Wird ein Entwurf danach gelöscht, bleibt eine Lücke.
- **Gesperrt:** Sobald das PDF auf dem Server liegt, lässt sich der Lieferschein nicht mehr ändern.
  Die PDF-Datei lässt sich über die App weder ersetzen noch löschen (auch nicht mit ihrem Ordner). Wurde sie über das Netzlaufwerk
  verändert, zeigt und verschickt der Server sie nicht mehr, bis die ursprüngliche Fassung wieder im Ordner liegt. Lieferscheine,
  die vor dieser Prüfung abgeschlossen wurden, haben keine Prüfsumme und werden nicht verglichen.
- **Ablage:** `<Projektordner>/Lieferscheine/`, ohne Projekt `Daten/Lieferscheine/`.
- **Wer sieht was:** eigene Lieferscheine jeder; alle abgeschlossenen Admins und Werkstattleiter mit dem Recht für Projekte.
  Das PDF im Ordner sehen alle, die den Ordner sehen.

## Firmenangaben und AGB

Stehen in `server/src/company.ts` (wie im Impressum). Die App holt sie vom Server, eine Änderung braucht also kein App-Update.
Die AGB sind im PDF verlinkt. Als Anhang lädt sie der Server von der Website (`termsUrl`), eine Fassung gilt einen Tag.
Ist die Website nicht erreichbar, geht die zuletzt geladene mit, sonst steht nur der Link in der E-Mail und die App sagt es.

## E-Mail

Über das Postfach aus docs/ueberstunden.md (`SMTP_*`). Absendername ist die Firma, Antworten gehen an `OFFICE_EMAIL`.

## API

| Methode | Pfad | Zweck |
| --- | --- | --- |
| GET | `/api/delivery-notes/info` | Firmenangaben, Büro-Adresse, Versand eingerichtet? |
| GET | `/api/delivery-notes` | Eigene Entwürfe und abgeschlossene, ohne Inhalt |
| GET | `/api/delivery-notes/suggestions` | Vorschläge: `products` (`name`, `unit`), `works` |
| GET | `/api/delivery-notes/orders?nr=1,2` | Was von diesen HIW-Aufträgen schon auf Lieferscheinen steht |
| GET, PUT, DELETE | `/api/delivery-notes/:id` | Entwurf laden, sichern (`customerName`, `data`), löschen |
| POST | `/api/delivery-notes/:id/number` | Nummer vergeben |
| PUT | `/api/delivery-notes/:id/pdf` | PDF ablegen und sperren: `?signedBy=…&projectId=…`, Inhalt `application/octet-stream` |
| GET | `/api/delivery-notes/:id/pdf` | PDF ansehen |
| POST | `/api/delivery-notes/:id/send` | Verschicken: `customerEmail`, `office`, `withTerms` |

Tabellen: `server/migrations/012_lieferscheine.sql`. App: `ios/JokeschApp/DeliveryNotes/`.
