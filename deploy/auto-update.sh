#!/usr/bin/env bash
# Spielt neue Versionen des App-Servers automatisch ein (Boss, 22.12.2026: „Ja, Updates automatisch ausführen.“).
#
# Läuft alle 5 Minuten über den systemd-Timer jokesch-auto-update.timer (Benutzer claude).
# Ablauf: neuer Stand auf GitHub main? -> Prüfungen auf GitHub grün? -> Sicherung von Image und Datenbank
# -> neu bauen und starten -> /health prüfen -> bei Fehler automatisch zurück auf die alte Version.
# Die Datenbank wird beim Zurückschalten NICHT zurückgespielt (neue Einträge gingen sonst verloren);
# die Sicherung liegt in $BACKUPS, falls es nötig ist.
#
# Ausgeführt wird NICHT diese Datei, sondern die von Hand installierte Kopie /usr/local/lib/jokesch/auto-update.sh
# (siehe README.md). So kann eine Änderung auf GitHub nicht selbst bestimmen, was auf der VM läuft.
set -euo pipefail

SRC="${JOKESCH_SRC:-$HOME/jokesch/src}"
BACKUPS="${JOKESCH_BACKUPS:-$HOME/jokesch/backups}"
LOGDIR="${JOKESCH_LOGS:-$HOME/jokesch/logs}"
BRANCH="${JOKESCH_BRANCH:-main}"
REPO="d5r5sw7sm6-glitch/jokesch-app"
HEALTH_URL="${JOKESCH_HEALTH_URL:-http://127.0.0.1:8090/health}"
IMAGE="${JOKESCH_IMAGE:-src-server}"
KEEP=10   # so viele automatische Sicherungen bleiben liegen

mkdir -p "$BACKUPS" "$LOGDIR"
LOG="$LOGDIR/auto-update.log"
log() { printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >>"$LOG"; }

# nie zwei Läufe gleichzeitig
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/jokesch-auto-update.lock"
flock -n 9 || exit 0

# Nur diese eine Compose-Datei, sonst würde Docker auch compose.yaml oder *.override.yaml aus dem Repo laden
dc() { docker compose -f "$SRC/docker-compose.yml" --project-directory "$SRC" "$@"; }

cd "$SRC"
if ! git fetch -q origin "$BRANCH"; then log "FEHLER: GitHub nicht erreichbar oder kein Zugriff"; exit 1; fi
# Zuletzt wirklich eingespielte Version. HEAD allein reicht nicht: Bricht ein Update mittendrin ab (z. B. Neustart
# der VM), steht dort schon die neue Version, obwohl noch die alte läuft.
deployed_file="$LOGDIR/auto-update.deployed"
old="$(cat "$deployed_file" 2>/dev/null || true)"
git cat-file -e "$old^{commit}" 2>/dev/null || old="$(git rev-parse HEAD)"
new="$(git rev-parse "origin/$BRANCH")"
[ "$old" = "$new" ] && exit 0

# schon einmal gescheitert? Dann erst die nächste Version wieder versuchen
failed_file="$LOGDIR/auto-update.failed"
if [ -f "$failed_file" ] && grep -qx "$new" "$failed_file"; then exit 0; fi

if ! git diff --quiet || ! git diff --cached --quiet; then
  log "ÜBERSPRUNGEN $new: lokale Änderungen in $SRC (auf der VM wird kein Code geändert)"
  exit 1
fi
if ! git merge-base --is-ancestor "$old" "$new"; then
  log "ÜBERSPRUNGEN $new: kein reiner Vorlauf von $old"
  exit 1
fi

# Hat sich am Server etwas geändert? Sonst nur den Stand nachziehen (z. B. App- oder Doku-Änderungen)
if [ "$(git rev-parse "$old:server")" = "$(git rev-parse "$new:server")" ] \
   && git diff --quiet "$old" "$new" -- docker-compose.yml; then
  git merge -q --ff-only "$new"
  echo "$new" >"$deployed_file"
  log "OK $new: keine Server-Änderung, nur Stand nachgezogen"
  if ! git diff --quiet "$old" "$new" -- deploy; then
    log "HINWEIS $new: deploy/ geändert, gilt erst nach Installation von Hand (siehe deploy/README.md)"
  fi
  exit 0
fi

# Servertests auf GitHub: Lauf von server.yml suchen, der genau diesen Server-Code getestet hat
# (server.yml läuft nur bei Änderungen unter server/, daher Vergleich über den Inhalt des Ordners)
want_tree="$(git rev-parse "$new:server")"
runs="$(curl -fsS -H 'Accept: application/vnd.github+json' \
  "https://api.github.com/repos/$REPO/actions/workflows/server.yml/runs?branch=$BRANCH&event=push&per_page=20" || true)"
if [ -z "$runs" ]; then log "WARTE $new: GitHub nicht erreichbar"; exit 0; fi
verdict=""
while IFS=$'\t' read -r sha status conclusion; do
  [ -n "$sha" ] || continue
  tree="$(git rev-parse "$sha:server" 2>/dev/null || true)"
  if [ "$tree" = "$want_tree" ]; then
    if [ "$status" != "completed" ]; then verdict="laeuft"
    elif [ "$conclusion" = "success" ]; then verdict="gruen"
    else verdict="rot"; fi
    break
  fi
done < <(printf '%s' "$runs" | jq -r '.workflow_runs[] | [.head_sha, .status, (.conclusion // "")] | @tsv')
case "$verdict" in
  gruen) ;;
  rot)
    log "ÜBERSPRUNGEN $new: Servertests auf GitHub sind rot"
    echo "$new" >>"$failed_file"
    exit 1 ;;
  *) exit 0 ;;   # Tests laufen noch oder es gibt noch keinen Lauf: beim nächsten Mal wieder schauen
esac

# Änderungen an Datenbank, Compose-Datei und Dockerfile warten auf Boss' Ja:
# Freigabe = Commit-Nummer in ~/jokesch/logs/auto-update.freigabe
if [ -n "$(git diff --name-only "$old" "$new" -- server/migrations server/Dockerfile docker-compose.yml)" ] \
   && ! grep -qx "$new" "$LOGDIR/auto-update.freigabe" 2>/dev/null; then
  if ! grep -qx "$new" "$LOGDIR/auto-update.wartet" 2>/dev/null; then
    log "WARTET $new: ändert Datenbank, Compose-Datei oder Dockerfile, braucht Freigabe (echo $new > $LOGDIR/auto-update.freigabe)"
    echo "$new" >"$LOGDIR/auto-update.wartet"
  fi
  exit 0
fi

stamp="$(date +%Y%m%d-%H%M%S)"
log "START $old -> $new"
# erst die Datenbank sichern; klappt das nicht, kein Update (und kein überflüssiges Image-Tag)
if ! (umask 077; dc exec -T db pg_dump -U jokesch jokesch | gzip >"$BACKUPS/jokesch-auto-$stamp.sql.gz"); then
  rm -f "$BACKUPS/jokesch-auto-$stamp.sql.gz"
  log "FEHLER $new: Datenbank-Sicherung fehlgeschlagen, Update nicht eingespielt (nächster Versuch in 5 Minuten)"
  exit 1
fi
# das Image, das gerade läuft; nach einem abgebrochenen Update kann „latest“ schon das neue sein
running="$(dc ps -q server | head -n 1 | xargs -r docker inspect -f '{{.Image}}' 2>/dev/null || true)"
docker image tag "${running:-$IMAGE:latest}" "$IMAGE:auto-vorher-$stamp"

healthy() {
  for _ in $(seq 1 45); do
    curl -fsS -m 3 "$HEALTH_URL" >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}

echo "$old" >"$deployed_file"   # gilt, bis die neue Version nachweislich läuft
git merge -q --ff-only "$new"
if dc up -d --build >>"$LOG" 2>&1 && healthy; then
  echo "$new" >"$deployed_file"
  log "OK $new läuft (Sicherung: Image $IMAGE:auto-vorher-$stamp, Datenbank jokesch-auto-$stamp.sql.gz)"
else
  log "FEHLER $new startet nicht sauber – schalte zurück auf $old"
  echo "$new" >>"$failed_file"
  git reset -q --hard "$old"
  docker image tag "$IMAGE:auto-vorher-$stamp" "$IMAGE:latest"
  dc up -d --no-build >>"$LOG" 2>&1 || true
  if healthy; then log "ZURÜCK auf $old, läuft wieder"; else log "ZURÜCK auf $old, aber /health antwortet nicht!"; fi
  exit 1
fi

# alte automatische Sicherungen aufräumen (die neuesten $KEEP bleiben)
ls -1t "$BACKUPS"/jokesch-auto-*.sql.gz 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f
docker image ls --format '{{.Tag}}' "$IMAGE" | grep '^auto-vorher-' | sort -r | tail -n +$((KEEP + 1)) \
  | xargs -r -I{} docker image rm "$IMAGE:{}" >/dev/null 2>&1 || true
