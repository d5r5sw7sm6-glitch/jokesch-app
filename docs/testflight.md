# Verteilung an Mitarbeiter mit TestFlight

Gebaut wird auf dem Mac des Inhabers. Xcode muss dort im Team „Jokesch GmbH“ angemeldet sein
(Xcode › Settings › Accounts).

## Einmalig

1. In [App Store Connect](https://appstoreconnect.apple.com/apps) die App anlegen: Plattform iOS,
   Hauptsprache Deutsch, Bundle-ID `de.jokesch.app`, SKU `jokesch-app`. Der Name muss im ganzen
   App Store frei sein, auf dem iPhone steht trotzdem „Jokesch“.
2. Unter „TestFlight“ eine Testgruppe anlegen und die Mitarbeiter einladen.

## Neue Version

```bash
cd ios
./testflight.sh               # nur bauen und prüfen
./testflight.sh --hochladen   # bauen und zu App Store Connect hochladen
```

Ohne `xcodegen` im Suchpfad: `XCODEGEN=/pfad/zu/xcodegen ./testflight.sh`.
Die Build-Nummer entsteht aus Datum und Uhrzeit. Eine TestFlight-Version läuft 90 Tage, spätestens
dann muss eine neue hochgeladen sein.

## Hinweise

- `ITSAppUsesNonExemptEncryption` steht auf „nein“: Die App nutzt nur HTTPS und Funktionen von iOS.
  Kommt eigene Verschlüsselung dazu, muss das neu geprüft werden.
- `PrivacyInfo.xcprivacy` nennt Schnittstellen, für die Apple einen Grund verlangt (UserDefaults,
  Dateidatum). Bei neuen Schnittstellen dieser Art ergänzen.
- Die App ist per Xcode installiert und per TestFlight dieselbe App: Eine ersetzt die andere,
  Anmeldung und Einstellungen bleiben.
