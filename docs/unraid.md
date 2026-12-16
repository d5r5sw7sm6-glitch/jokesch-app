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
