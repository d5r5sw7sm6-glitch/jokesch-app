# Verteilung an Mitarbeiter mit TestFlight

Gebaut wird auf dem Mac des Inhabers. Xcode muss dort im Team „Jokesch GmbH“ angemeldet sein
(Xcode › Settings › Accounts).

## Einmalig

1. In [App Store Connect](https://appstoreconnect.apple.com/apps) die App anlegen: Plattform iOS,
   Hauptsprache Deutsch, Bundle-ID `de.jokesch.app`, SKU `jokesch-app`. Der Name muss im ganzen
   App Store frei sein, auf dem iPhone steht trotzdem „Jokesch“.
2. Alle Mitarbeiter sind interne Tester (Entscheidung 22.12.2026), dadurch entfällt Apples Prüfung.
   Jeden unter „Benutzer und Zugriff“ mit der Rolle „Marketing“ einladen, ohne Zusatzrechte und nur
   mit Zugriff auf diese App. Die Einladung gilt 3 Tage. Wer die Firma verlässt, wird dort entfernt.
3. Unter „TestFlight“ eine interne Gruppe mit automatischer Verteilung anlegen und alle hinzufügen.
   Erst danach verschickt TestFlight die eigentliche Einladung zur App. Die erste E-Mail (Apple
   Developer) macht den Mitarbeiter nur zum Benutzer des Kontos.

## Neue Version

Vor jedem Upload `MARKETING_VERSION` in `ios/project.yml` um einen Schritt erhöhen (0.1.0, 0.1.1, …, 0.1.9, 0.2.0).
Die App zeigt sie unter „Mehr“ ganz unten rechts.

```bash
cd ios
./testflight.sh               # nur bauen und prüfen
./testflight.sh --hochladen   # bauen und zu App Store Connect hochladen
```

Ohne `xcodegen` im Suchpfad: `XCODEGEN=/pfad/zu/xcodegen ./testflight.sh`.
Die Build-Nummer entsteht aus Datum und Uhrzeit. Eine TestFlight-Version läuft 90 Tage, spätestens
dann muss eine neue hochgeladen sein.

### Upload-Schlüssel

Ohne Schlüssel nutzt Xcode das angemeldete Apple-Konto, dann muss der Mac entsperrt sein (sonst
„Failed to Use Accounts“). Mit einem API-Schlüssel aus App Store Connect (Team-Schlüssel, Zugriff
„Admin“, sonst verweigert Apple die Signatur) entfällt das. Er liegt nur auf dem Mac, nie im Repository:

- `~/.appstoreconnect/private_keys/AuthKey_<Schlüssel-ID>.p8` (Rechte 600, Ordner 700)
- `~/.appstoreconnect/jokesch.env` mit `ASC_KEY_ID=…` und `ASC_ISSUER_ID=…`

Widerrufen unter „Benutzer und Zugriff“ › „Integrationen“.

## Hinweise

- `ITSAppUsesNonExemptEncryption` steht auf „nein“: Die App nutzt nur HTTPS und Funktionen von iOS.
  Kommt eigene Verschlüsselung dazu, muss das neu geprüft werden.
- `PrivacyInfo.xcprivacy` nennt Schnittstellen, für die Apple einen Grund verlangt (UserDefaults,
  Dateidatum). Bei neuen Schnittstellen dieser Art ergänzen.
- Die App ist per Xcode installiert und per TestFlight dieselbe App: Eine ersetzt die andere,
  Anmeldung und Einstellungen bleiben.
