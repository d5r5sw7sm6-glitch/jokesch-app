# Anmeldung absichern

## Zwei-Faktor-Anmeldung (Ente Auth oder eine andere Authenticator-App)

Einrichten können sie nur Administratoren in der App unter **Mehr › Sicherheit**:

1. **Eigener Eintrag:** Jeder Administrator legt seinen Eintrag „Jokesch App: <Benutzername>“ an und bestätigt ihn mit
   einem Code. Ab dann braucht er bei jeder **neuen** Anmeldung einen Code. Dazu gibt es acht Notfall-Codes, jeder
   gilt einmal.
2. **Eintrag „Mitarbeiter“:** ein gemeinsamer Eintrag für alle Administratoren. Wer kein Administrator ist, fragt bei
   einer neuen Anmeldung einen Administrator nach dem aktuellen Code. Jeder Code gilt nur für eine Anmeldung.
3. **Code verlangen:** Der Schalter geht erst an, wenn der Eintrag „Mitarbeiter“ und die eigenen Einträge aller
   Administratoren eingerichtet sind.

Angemeldete Geräte bleiben angemeldet. Auch die Freigabeseite im Browser (`/freigabe`) fragt nach dem Code. App-Versionen
vor 0.1.2 haben kein Feld dafür und müssen für eine neue Anmeldung erst aktualisiert werden.

Hat ein Administrator Handy und Notfall-Codes verloren, setzt ein anderer seinen Eintrag zurück. Ist kein anderer mehr
da, hilft nur der Weg über die Datenbank auf dem Server:

```sql
-- Eintrag eines Administrators entfernen
DELETE FROM totp_secrets WHERE scope = (SELECT id::text FROM users WHERE lower(username) = 'benutzername');
-- Code-Pflicht für alle ausschalten
UPDATE security_settings SET code_required = false;
```

## Sperre von Adressen

Nach 10 falschen Anmeldungen innerhalb von 24 Stunden ist die Internetadresse 24 Stunden gesperrt. Gezählt werden
Passwörter und Codes in der App und auf der Freigabeseite sowie Passwörter von Kunden-Links. Bei IPv6 gilt die Sperre
für das /64-Netz.

- Gesperrt sind nur neue Anmeldungen. Wer schon angemeldet ist, arbeitet normal weiter.
- Alle Administratoren bekommen eine Mitteilung und heben die Sperre unter **Mehr › Sicherheit** auf.
- Zusätzlich bremst der Server je Benutzername und Adresse für 15 Minuten.

Notfalls auf dem Server: `DELETE FROM blocked_addresses; DELETE FROM login_attempts;`

## API

Alle Routen unter `/api/security` sind nur für Administratoren.

| Route | Zweck |
| --- | --- |
| `GET /security/two-factor` | Stand der Einrichtung |
| `POST /security/two-factor/start` | neuer Eintrag: `{ entry: "own" \| "staff", password }` |
| `POST /security/two-factor/confirm` | Eintrag bestätigen: `{ entry, code }`, liefert beim eigenen die Notfall-Codes |
| `POST /security/two-factor/staff` | Eintrag „Mitarbeiter“ noch einmal zeigen: `{ password }` |
| `PUT /security/two-factor/required` | Pflicht für alle: `{ required, password }` |
| `POST /security/two-factor/reset` | Eintrag eines anderen Administrators entfernen: `{ userId, password }` |
| `GET /security/blocked-addresses` | gesperrte Adressen |
| `POST /security/blocked-addresses/release` | Sperre aufheben: `{ address }` |

`POST /auth/login` antwortet mit `codeRequired: "own"` oder `"admin"`, wenn Benutzername und Passwort stimmen und nur der
Code fehlt; die Anmeldung wird dann mit `code` wiederholt.
