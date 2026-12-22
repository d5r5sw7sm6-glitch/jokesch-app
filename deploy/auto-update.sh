#!/usr/bin/env bash
# Spielt neue Versionen des App-Servers automatisch ein (Boss, 22.12.2026: „Ja, Updates automatisch ausführen.“).
#
# Läuft alle 5 Minuten über den systemd-Timer jokesch-auto-update.timer (Benutzer claude).
# Ablauf: neuer Stand auf GitHub main? -> Prüfungen auf GitHub grün? -> Sicherung von Image und Datenbank
# -> neu bauen und starten -> /health prüfen -> bei Fehler automatisch zurück auf die alte Version.
# Die Datenbank wird beim Zurückschalten NICHT zurückgespielt (neue Einträge gingen sonst verloren);
# die Sicherung liegt in $BACKUPS, falls es nötig ist.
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

cd "$SRC"
git fetch -q origin "$BRANCH"
old="$(git rev-parse HEAD)"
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

# Prüfungen auf GitHub (Servertests) müssen fertig und grün sein
checks="$(curl -fsS -H 'Accept: application/vnd.github+json' \
  "https://api.github.com/repos/$REPO/commits/$new/check-runs?per_page=100" || true)"
if [ -z "$checks" ]; then log "WARTE $new: GitHub nicht erreichbar"; exit 0; fi
pending="$(printf '%s' "$checks" | jq '[.check_runs[] | select(.status != "completed")] | length')"
bad="$(printf '%s' "$checks" | jq '[.check_runs[] | select(.conclusion != null and (.conclusion | IN("success","skipped","neutral") | not))] | length')"
if [ "$pending" != "0" ]; then exit 0; fi
if [ "$bad" != "0" ]; then
  log "ÜBERSPRUNGEN $new: Prüfungen auf GitHub nicht grün"
  echo "$new" >>"$failed_file"
  exit 1
fi

stamp="$(date +%Y%m%d-%H%M%S)"
log "START $old -> $new"
docker image tag "$IMAGE:latest" "$IMAGE:auto-vorher-$stamp"
docker compose exec -T db pg_dump -U jokesch jokesch | gzip >"$BACKUPS/jokesch-auto-$stamp.sql.gz"

healthy() {
  for _ in $(seq 1 45); do
    curl -fsS -m 3 "$HEALTH_URL" >/dev/null 2>&1 && return 0
    sleep 2
  done
  return 1
}

git merge -q --ff-only "origin/$BRANCH"
if docker compose up -d --build >>"$LOG" 2>&1 && healthy; then
  log "OK $new läuft (Sicherung: Image $IMAGE:auto-vorher-$stamp, Datenbank jokesch-auto-$stamp.sql.gz)"
else
  log "FEHLER $new startet nicht sauber – schalte zurück auf $old"
  echo "$new" >>"$failed_file"
  git reset -q --hard "$old"
  docker image tag "$IMAGE:auto-vorher-$stamp" "$IMAGE:latest"
  docker compose up -d --no-build >>"$LOG" 2>&1 || true
  if healthy; then log "ZURÜCK auf $old, läuft wieder"; else log "ZURÜCK auf $old, aber /health antwortet nicht!"; fi
  exit 1
fi

# alte automatische Sicherungen aufräumen (die neuesten $KEEP bleiben)
ls -1t "$BACKUPS"/jokesch-auto-*.sql.gz 2>/dev/null | tail -n +$((KEEP + 1)) | xargs -r rm -f
docker image ls --format '{{.Tag}}' "$IMAGE" | grep '^auto-vorher-' | sort -r | tail -n +$((KEEP + 1)) \
  | xargs -r -I{} docker image rm "$IMAGE:{}" >/dev/null 2>&1 || true
