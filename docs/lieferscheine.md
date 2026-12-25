# Lieferscheine vom iPad

Mitarbeiter füllen den Lieferschein beim Kunden in fünf Schritten aus (Kunde, Zeit, Arbeiten, Produkte, Abgleich).
Der Kunde unterschreibt, das PDF liegt danach auf dem Server und geht auf Wunsch per E-Mail raus.
Den Reiter „Lieferscheine“ gibt es nur auf dem iPad, nicht auf iPhone und Mac.

## Ablauf und Regeln

- **Kunde:** aus dem heutigen Kalender, aus HIW oder frei eingetragen. In HIW wird nichts geschrieben.
- **Zeit:** Wer am selben Tag genau dieselbe Zeit hat, zählt als Team („5,5 Teamstunden“), sonst Einzel- oder Helferstunden.
  Wer Helfer ist, merkt sich das iPad.
- **Entwürfe** liegen sofort auf dem iPad und kurz danach auf dem Server, nur für den Ersteller sichtbar.
  Ohne Netz geht alles bis zum Abgleich; für die Nummer und das Abschließen braucht das iPad Verbindung zum Server.
- **Nummer:** `LS-Jahr-laufende Nummer`, vergibt der Server beim Abgleich. Wird ein Entwurf danach gelöscht, bleibt eine Lücke.
- **Gesperrt:** Sobald das PDF auf dem Server liegt, lässt sich der Lieferschein nicht mehr ändern.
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
| GET, PUT, DELETE | `/api/delivery-notes/:id` | Entwurf laden, sichern (`customerName`, `data`), löschen |
| POST | `/api/delivery-notes/:id/number` | Nummer vergeben |
| PUT | `/api/delivery-notes/:id/pdf` | PDF ablegen und sperren: `?signedBy=…&projectId=…`, Inhalt `application/octet-stream` |
| GET | `/api/delivery-notes/:id/pdf` | PDF ansehen |
| POST | `/api/delivery-notes/:id/send` | Verschicken: `customerEmail`, `office`, `withTerms` |

Tabellen: `server/migrations/012_lieferscheine.sql`. App: `ios/JokeschApp/DeliveryNotes/`.
