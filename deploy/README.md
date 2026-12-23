# Automatische Server-Updates

Seit 22.12.2026 spielt die VM neue Versionen selbst ein (Wunsch von Boss, ohne Freigabe je Update).

- `auto-update.sh` prüft alle 5 Minuten GitHub `main`. Ändert der neue Stand nichts am Server (nur App oder Doku),
  wird er nur nachgezogen, ohne Neubau. Sonst muss der Lauf von `server.yml` für genau diesen Server-Code
  grün sein (läuft er noch, wartet das Skript). Dann sichert es das laufende Image (`src-server:auto-vorher-…`) und die Datenbank
  (`~/jokesch/backups/jokesch-auto-….sql.gz`), baut neu und prüft `/health`.
- Startet der Server nicht sauber, schaltet es automatisch auf die alte Version zurück. Die Datenbank bleibt
  dabei, wie sie ist (Sicherung liegt bereit). Eine gescheiterte Version wird nicht noch einmal versucht.
- Protokoll: `~/jokesch/logs/auto-update.log`. Die letzten 10 Sicherungen bleiben liegen.
- Auf der VM wird kein Code geändert; bei lokalen Änderungen bricht das Skript ab.
- **Datenbank-Änderungen** (`server/migrations`), `docker-compose.yml` und `server/Dockerfile` warten auf Boss' Ja.
  Freigeben: `echo <commit> > ~/jokesch/logs/auto-update.freigabe`, beim nächsten Lauf geht es weiter.
- Es läuft nur die **von Hand installierte Kopie** `/usr/local/lib/jokesch/auto-update.sh` (gehört root). Änderungen
  unter `deploy/` wirken erst, wenn sie jemand geprüft und neu installiert hat (siehe unten).
- Die zuletzt erfolgreich eingespielte Version steht in `~/jokesch/logs/auto-update.deployed`. Ein abgebrochenes
  Update wird dadurch beim nächsten Lauf wiederholt.

## Einrichten (einmal, als Benutzer claude)

```sh
sudo install -D -o root -g root -m 755 ~/jokesch/src/deploy/auto-update.sh /usr/local/lib/jokesch/auto-update.sh
mkdir -p ~/.config/systemd/user
cp ~/jokesch/src/deploy/systemd/jokesch-auto-update.* ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now jokesch-auto-update.timer
```

Neue Fassung des Skripts übernehmen: Unterschied ansehen
(`diff /usr/local/lib/jokesch/auto-update.sh ~/jokesch/src/deploy/auto-update.sh`), dann die `sudo install`-Zeile wiederholen.

Abschalten: `systemctl --user disable --now jokesch-auto-update.timer`.
Braucht `git`, `jq`, `curl`, `flock`, Docker ohne sudo und `loginctl enable-linger claude`.
