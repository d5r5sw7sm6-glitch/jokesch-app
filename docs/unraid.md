# Betrieb auf Unraid (getestet für Unraid 7.4)

Der App-Server läuft eigenständig, ohne OpenCloud: eigene Konten, Projektordner auf einer
Unraid-Freigabe und Kunden-Links. Er braucht eine PostgreSQL-Datenbank, entweder als eigenen
Container (Standard) oder eure vorhandene (siehe unten).

## Einrichtung

1. **Freigabe für Projektordner anlegen:** In Unraid unter *Shares* eine Freigabe `Projekte`
   anlegen (SMB-Export nach Bedarf, z. B. *Private* mit Lese-/Schreibrecht für die Büro-Konten).
   Hier legt die App für jedes Projekt `Kunde/Projekt/Fotos|Dokumente|Pläne|Kunde` an.
   Im Büro ist sie dann als Netzlaufwerk `\\<unraid>\Projekte` erreichbar.
2. Plugin **Docker Compose Manager** installieren (Apps / Community Applications).
3. Dieses Repository nach `/mnt/user/appdata/jokesch-app/src` legen.
4. `.env.example` nach `.env` kopieren und ausfüllen: `ADMIN_USERNAME`, `ADMIN_PASSWORD`,
   `PROJECTS_DIR`, `PUBLIC_URL` und `POSTGRES_PASSWORD` bzw. `DATABASE_URL`.
5. Im Compose Manager einen Stack auf diesen Ordner anlegen und starten.
   Alternativ per Terminal: `docker compose up -d --build`.
6. Den Server (Standard: Port 8090) über euren Reverse Proxy mit HTTPS erreichbar machen,
   z. B. `https://app.jokesch.net`. Diese Adresse kommt in `ios/Config.xcconfig` als
   `APP_SERVER_URL` und in `.env` als `PUBLIC_URL` (für Kunden-Links).
7. In der App mit dem Admin anmelden, unter *Mehr → Passwort ändern* ein eigenes Passwort setzen
   und unter *Mehr → Mitarbeiter und Rollen* die Konten der Mitarbeiter anlegen.
   Danach `ADMIN_PASSWORD` in `.env` wieder leeren.

Der Container läuft als `nobody:users` (99:100) und legt Dateien mit offenen Rechten an, wie es
Unraid für Freigaben erwartet. So können Mitarbeiter dieselben Dateien auch im Büro bearbeiten.

## Als Netzlaufwerk am PC und Mac

- Windows: im Explorer `\\<unraid>\Projekte` eingeben. Mac: im Finder *Gehe zu → Mit Server verbinden*,
  `smb://<unraid>/Projekte`. Anmelden mit einem Unraid-Benutzer, der Lese-/Schreibrecht auf die Freigabe hat.
- `Daten/` ist der Bereich **Daten** in der App: hier frei Ordner und Dateien ablegen, beliebig tief.
  Alle angemeldeten Mitarbeiter sehen ihn; löschen dürfen in der App nur, wer Projekte verwalten darf.
- `ProMap/` gehört der iPad-App ProMap und ist über das Netzlaufwerk gesperrt, siehe [promap.md](promap.md).
- `Kunde/Projekt/…` sind die Projektordner. Dateien darin erscheinen in der App unter *Projekt → Dateien*.
  Kunden- und Projektordner **nicht umbenennen oder verschieben**, sonst findet die App sie nicht mehr.
- Neue Projekte weiterhin in der App anlegen: ein von Hand angelegter Kundenordner wird kein Projekt.
- Die App liest einen Ordner beim Öffnen neu ein. Hilfsdateien (`Thumbs.db`, `.DS_Store`, `~$…`) blendet sie aus.

## Sicherung

- **Projektordner:** die Freigabe `Projekte` in euer normales Unraid-Backup aufnehmen.
- **Datenbank:** bei eigenem Container den Ordner `/mnt/user/appdata/jokesch-app/postgres`
  (am besten per `pg_dump`, z. B. nächtlich), bei vorhandener PostgreSQL deren Backup.

## Kunden-Links

In der App unter *Projekt → Kunden-Link* einen Link auf einen Ordner (Standard: `Kunde`)
erstellen, optional mit Passwort und Ablaufdatum. Der Kunde sieht unter `PUBLIC_URL/s/…` eine
Seite im Jokesch-Design mit allen Dateien des Ordners zum Ansehen und Herunterladen.
Links lassen sich in der App jederzeit zurückziehen.

## Vorhandene PostgreSQL nutzen

Statt eines eigenen Datenbank-Containers kann der App-Server eine bereits laufende PostgreSQL (ab Version 13, empfohlen 16) mitbenutzen. Die App bekommt darin eine eigene Datenbank mit eigenem Benutzer und berührt keine anderen Daten. Redis ist dafür nicht geeignet.

1. In der vorhandenen PostgreSQL einmalig anlegen (z. B. über die Konsole des Containers, `psql -U postgres`). Das Passwort wählst du selbst:
   ```sql
   CREATE USER jokesch WITH PASSWORD 'langes-passwort';
   CREATE DATABASE jokesch OWNER jokesch;
   ```
2. In `.env` die Verbindung eintragen:
   `DATABASE_URL=postgres://jokesch:langes-passwort@<IP-des-Unraid>:5432/jokesch`
   Liegen beide Container im selben benutzerdefinierten Docker-Netz, geht statt der IP auch der Containername.
3. Starten: `docker compose -f docker-compose.external-db.yml up -d --build`

Die Tabellen legt der Server beim ersten Start selbst an. Wird die vorhandene PostgreSQL schon gesichert, ist die App-Datenbank automatisch im Backup enthalten.
