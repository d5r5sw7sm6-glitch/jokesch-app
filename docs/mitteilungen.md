# Neuigkeiten, Zahl am App-Symbol und Mitteilungen

iOS erlaubt am App-Symbol nur **eine** Zahl. Sie zählt alles Ungelesene, das der Benutzer sehen darf.
In der App trennt die Glocke oben rechts:

| | Nur für dich (orange) | Neues für alle (blau) |
| --- | --- | --- |
| Chat | Projekt-Chats, in denen man Mitglied ist | Firmen-Chat, übrige sichtbare Projekt-Chats |
| Termine | eigene (HIW-Farbe, „[Name]“ im Titel oder selbst angelegt), auch wenn man sie gerade verloren hat | Termine der Kollegen |
| Projekte | man wurde als Mitglied eingetragen | Projekt für alle freigegeben |
| Überstunden | Entscheidung oder Buchung; für Freigebende die offenen Anträge | |
| Urlaub | Entscheidung, Nachtrag, Hinweis auf Resturlaub im Herbst; für Entscheidende die offenen Anträge | |

- Wer etwas selbst ändert, bekommt dazu keine Neuigkeit.
- „Nur für dich“ meldet sich mit Ton, „Neues für alle“ leise. Mehr als drei Mitteilungen auf einmal werden zusammengefasst.
- Termine, Projekte und Überstunden gelten als gelesen, sobald die Liste hinter der Glocke geschlossen wird.
  Chats zählen, bis man sie öffnet, Anträge, bis sie entschieden sind.
- Der Server vergleicht den Kalender alle 2 Minuten mit dem letzten Stand (60 Tage voraus). So fallen auch Termine
  aus HIW und Google auf. Nach dem ersten Start wird nur gemerkt, nichts gemeldet.
- Neue Dateien und Fotos zählen nicht.

## Einrichtung

1. Im [Apple-Entwicklerkonto](https://developer.apple.com/account/resources/authkeys/add) einen Schlüssel mit
   „Apple Push Notifications service (APNs)“ für „Sandbox & Production“ anlegen und laden (geht nur einmal).
2. Datei als `apns_key.p8` in `SECRETS_DIR` legen, lesbar für den Container (Benutzer 99:100). Nie ins Git.
3. In `.env` `APNS_KEY_ID` setzen und den Server neu starten. Im Protokoll steht dann „Mitteilungen ans iPhone eingerichtet“.
4. App neu installieren und Mitteilungen erlauben.

Ohne Schlüssel läuft alles andere; die Zahl am Symbol stimmt dann nur, solange die App offen ist.

Texte der Mitteilungen (Absender, Projekt, Termin) laufen über Apples Server.

Code: `server/src/news.ts`, `server/src/calendar-watch.ts`, `server/src/push.ts`, `server/src/routes/news.ts`,
`ios/JokeschApp/App/Notifications.swift`, `ios/JokeschApp/Views/NewsView.swift`.
