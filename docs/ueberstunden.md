# Überstunden und Freizeit

Jeder Mitarbeiter hat in der App ein Stundenkonto (*Mehr → Meine Überstunden*). Überstunden werden
nicht ausgezahlt, sondern nur als Freizeit abgebaut.

**Stand = Anfangsstand + freigegebene Überstunden − freigegebene Freizeit**

## Ablauf

- Pflicht sind nur Datum und Dauer; Kunde (auch aus HIW) und Tätigkeit sind freiwillig. Keine Uhrzeiten.
- Eintrag von Hand oder per Sprache. Die App liest aus dem Satz Datum, Dauer, Kunde und Tätigkeit und
  füllt damit das Formular; gesichert wird erst nach Prüfung. Kann das iPhone Deutsch auf dem Gerät
  erkennen, bleibt die Sprache dort, sonst läuft die Erkennung über Apple.
- Jeder Eintrag und jeder Freizeitantrag wartet auf Freigabe. Eine Ablehnung braucht einen Grund.
- Freigegebene Einträge kann der Mitarbeiter nicht mehr ändern.
- Eigene Anträge kann nur ein Admin selbst freigeben.
- Freizeit geht nur bis zum aktuellen Stand. Beantragt wird sie als „Überstunden abbauen“ unter *Urlaub*, siehe [urlaub.md](urlaub.md).
- Das Büro kann Freizeit auch direkt buchen und den Anfangsstand eintragen.
- Excel-Tabelle (*Mehr → Stundenkonten*) mit den Blättern Überstunden, Freizeit und Stand je Mitarbeiter.

## Rechte

Admins dürfen alles. Beim Werkstattleiter sind die Rechte mit der Rolle eingeschaltet (außer der E-Mail), bei der Buchhaltung „Übersicht sehen“ und „Freizeit buchen“. Für alle anderen schaltet ein Admin die Rechte einzeln frei
(Personenliste, Menü am Namen, *Rechte für Überstunden und Urlaub*):

| Recht | Feld | Beispiel |
| --- | --- | --- |
| Übersicht sehen, Excel | `canViewOvertime` | Buchhaltung, Werkstattleiter |
| Anträge freigeben | `canApproveOvertime` | Werkstattleiter |
| Freizeit und Anfangsstand buchen | `canBookTimeOff` | Buchhaltung |
| E-Mail bei neuen Anträgen (nur wer freigeben darf) | `notifyOvertime` | Werkstattleiter |

## E-Mail und Freigabe im Browser

Bei jedem neuen oder geänderten Antrag bekommen die eingestellten Personen eine E-Mail mit einem Link auf
`PUBLIC_URL/freigabe/<id>`. Dort melden sie sich mit ihrem App-Konto an und entscheiden per Knopf.
Der Aufruf des Links allein gibt nichts frei, denn manche Mailprogramme öffnen Links automatisch.

### Postfach einrichten

1. Ein eigenes Absender-Postfach beim Mail-Anbieter anlegen (z. B. `app@…`), nur für den Versand.
   Ein Postfach ist nötig, eine bloße Weiterleitung oder ein Alias kann meist nicht senden.
2. Das Passwort als Datei `smtp_password` in `SECRETS_DIR` ablegen, lesbar für den Container
   (**nie ins Git, nie in den Chat**).
3. In `.env` eintragen:

   | Variable | Wert |
   | --- | --- |
   | `SMTP_HOST` | Postausgangsserver des Anbieters |
   | `SMTP_PORT` | `587` (STARTTLS, Standard) oder `465` (TLS) |
   | `SMTP_USER` | Anmeldename, meist die Adresse des Postfachs |
   | `SMTP_FROM` | nur wenn der Absender anders lautet als `SMTP_USER` |

   `PUBLIC_URL` muss die öffentliche HTTPS-Adresse sein, sonst enthält die E-Mail keinen Link.
4. Server neu starten.
5. In der App bei der Person die E-Mail-Adresse eintragen, *E-Mail bei neuen Anträgen* einschalten und
   *Sichern und Test-E-Mail senden* antippen. Fehler des Postfachs zeigt die App direkt an.
6. Landet die Test-E-Mail im Spam, beim Domain-Anbieter SPF und DKIM für das Postfach prüfen.

Ohne Postfach funktioniert alles andere; es kommen nur keine E-Mails.

## Schnittstelle

| Methode | Pfad (unter `/api`) | Wer |
| --- | --- | --- |
| GET | `/overtime` (eigenes Konto), `/overtime/pending` (eigene Rechte, wartende Anträge) | alle |
| POST / PUT / DELETE | `/overtime`, `/overtime/:id` (`kind`, `date`, `minutes`, `customerName`, `hiwKundnr`, `note`) | alle, nur eigene |
| GET | `/overtime/requests` | Freigabe |
| POST | `/overtime/:id/decision` (`status`, `reason`, `version`) | Freigabe |
| GET | `/overtime/accounts`, `/overtime/accounts/:userId`, `/overtime/export?from=&to=` | Übersicht oder Buchen |
| POST / DELETE | `/overtime/bookings`, `/overtime/bookings/:id` | Buchen |
| PUT | `/overtime/accounts/:userId/start` (`minutes`) | Buchen |
| POST | `/overtime/mail-test` (`userId`) | Admin |

Der Server prüft bei `version`, ob der Antrag seit dem Anzeigen geändert wurde.

Code: `server/src/overtime*.ts`, `server/src/mail.ts`, `server/src/routes/overtime.ts`,
`server/src/routes/approval-public.ts`, `ios/JokeschApp/Overtime/`.
