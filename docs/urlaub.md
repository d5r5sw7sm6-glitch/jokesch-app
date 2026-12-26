# Urlaub und freie Tage

Unter *Mehr → Urlaub* beantragt jeder Mitarbeiter freie Tage und sieht sein Konto. Chef, Stellvertreter und
Buchhaltung entscheiden Anträge und pflegen Konten in demselben Bereich.

**Rest = Anspruch + Übertrag + Korrekturen − genommen − geplant**

Beantragte Tage stehen getrennt daneben und sind für neue Anträge schon verplant. Abgezogen werden sie erst mit der Genehmigung.

## Antrag

| Art | Konto |
| --- | --- |
| Erholungsurlaub | Urlaubskonto, in Tagen |
| Überstunden abbauen | Stundenkonto, in Stunden; ein Tag = 8 Stunden, auch einzelne Stunden (Viertelstunden) |
| Sonderurlaub, Unbezahlt frei | keines |

- Ganze Tage, Vormittag oder Nachmittag; bei mehreren Tagen können der erste und der letzte halb sein.
- Nicht gezählt werden freie Wochentage, Feiertage in NRW (rechnet der Server aus dem Osterdatum) und Betriebsferien.
- Nicht möglich: Überschneidung mit eigenen Anträgen, Sperrzeiten, kein Arbeitstag, zu wenig Rest oder Stunden,
  vergangene Tage. Vergangenes trägt die Buchhaltung unter *Konten* nach; es zählt dort sofort.
- Offene Anträge zieht der Mitarbeiter selbst zurück. Genehmigte gibt er zurück, das bestätigt, wer sie genehmigen darf.
- Wer entscheidet, sieht Konto vorher und nachher, eigene Termine des Mitarbeiters in der Zeit und wer sonst fehlt.
  Termine aus HIW sind erst 60 Tage vorher bekannt.

Genehmigter Überstundenabbau steht als Freizeit auf dem Stundenkonto (`overtime.leave_request_id`, ein Eintrag je Tag) und
lässt sich nur unter *Urlaub* ändern. Geleistete Überstunden laufen weiter wie in [ueberstunden.md](ueberstunden.md).

## Konto

- Der Anspruch gilt je Jahr. Fehlt ein Jahr, gilt der letzte weiter, mit einem Hinweis zum Prüfen.
- Ohne eigene Angabe ist der Übertrag der Rest des Vorjahres. Er verfällt nicht automatisch; dafür trägt die Buchhaltung einen Wert ein.
- Neue Arbeitstage gelten ab einem Datum, früherer Urlaub bleibt gleich. Betriebsferien zählen bei allen als geplant.
- Korrekturen brauchen einen Grund. Jede Änderung steht im Verlauf (`leave_log`), den die App nie löscht.
- Ab 1. Oktober bekommt jeder mit nicht beantragtem Urlaub einmal im Jahr einen Hinweis; auch das steht im Verlauf.

## Rechte

| Wer | Darf | Feld |
| --- | --- | --- |
| Admin (Chef) | alles, auch eigene Anträge genehmigen, Betriebsferien und Sperrzeiten | |
| Stellvertreter | Urlaub genehmigen, solange es eingeschaltet ist (*Regeln* oder Rechte der Person) | `canApproveLeave` |
| Buchhaltung (mit der Rolle eingeschaltet) | Konten pflegen und Tage nachtragen | `canManageLeave` |
| Werkstattleiter, Buchhaltung | Überstundenabbau genehmigen, einer reicht | `canApproveOvertime` oder `canBookTimeOff` |

Außer dem Admin entscheidet niemand über eigene Anträge. Kollegen sehen im Kalender nur, wer fehlt, nicht warum.

## Firmenkalender

Genehmigte Tage stehen als ganztägiger Termin im gemeinsamen Google-Kalender: „[HIW-Farbe] Urlaub“, bei allen anderen Arten nur
„abwesend“. Maßgeblich ist die App: Gelöschte oder verschobene Termine stellt der Server stündlich wieder her, und bei einem
Ausfall von Google holt er Verpasstes nach. Diese Termine werden nicht allen als neu gemeldet und lassen sich im Kalender der App
nicht ändern. Über den Abgleich landen sie auch in HIW, wie jeder andere Termin.

## Schnittstelle (unter `/api`)

| Methode | Pfad | Wer |
| --- | --- | --- |
| GET | `/leave?year=`, `/leave/pending`, `/leave/calendar?from=&to=`, `/leave/requests/:id` | alle |
| POST | `/leave/check` (nur rechnen), `/leave`, `/leave/requests/:id/withdraw`, `/leave/requests/:id/cancel` | alle, nur eigene |
| GET / POST | `/leave/requests`, `/leave/requests/:id/decision` (`status`, `reason`, `version`) | wer entscheiden darf |
| GET / PUT | `/leave/accounts?year=`, `/leave/accounts/:userId` | Konten |
| GET / POST / DELETE | `/leave/rules`, `/leave/blocks`, `/leave/blocks/:id` | Admin |

Code: `server/src/leave*.ts`, `server/src/routes/leave.ts`, `server/migrations/013_urlaub.sql`, `ios/JokeschApp/Leave/`.
