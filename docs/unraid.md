# Betrieb auf Unraid

Der App-Server läuft als zwei Container (Server + PostgreSQL) neben OpenCloud.

1. Plugin **Docker Compose Manager** installieren (Community Applications).
2. Dieses Repository nach `/mnt/user/appdata/jokesch-app/src` klonen.
3. `.env.example` nach `.env` kopieren und ausfüllen (`OPENCLOUD_URL`, `ADMIN_USERNAMES`, `POSTGRES_PASSWORD`).
4. Im Compose Manager einen Stack auf diesen Ordner anlegen und starten.
   Alternativ per Terminal: `docker compose up -d --build`.
5. Den Server (Standard: Port 8090) über euren Reverse Proxy unter einer eigenen
   Adresse mit HTTPS erreichbar machen, z. B. `https://app.jokesch.de`.
   Diese Adresse kommt in `ios/Config.xcconfig` als `APP_SERVER_URL`.

Daten liegen in `/mnt/user/appdata/jokesch-app/postgres`. Diesen Ordner ins Backup aufnehmen.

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
