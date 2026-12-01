#!/usr/bin/env bash
# Construit la version web (Supabase Cloud) et la déploie sur le VPS.
# Usage : deploy/web/deploy.sh   (depuis n'importe où, alias SSH « oracle »)
# Sous Windows : depuis Git Bash (bash deploy/web/deploy.sh).
set -euo pipefail

HOST="${FINFLOW_HOST:-oracle}"
REMOTE_DIR="finflow-web"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

cd "$ROOT"
flutter build web --release --dart-define-from-file=env/prod.json

ssh "$HOST" "mkdir -p $REMOTE_DIR/site"
if command -v rsync >/dev/null 2>&1; then
  rsync -az --delete build/web/ "$HOST:$REMOTE_DIR/site/"
  rsync -az deploy/web/compose.yaml deploy/web/Caddyfile "$HOST:$REMOTE_DIR/"
else
  # Pas de rsync (Git Bash sous Windows) : on vide site/ puis on y décompresse
  # le build. Le dossier reste en place : il est monté dans le conteneur.
  tar -C build/web -czf - . |
    ssh "$HOST" "find $REMOTE_DIR/site -mindepth 1 -delete && tar -xzf - -C $REMOTE_DIR/site"
  scp -q deploy/web/compose.yaml deploy/web/Caddyfile "$HOST:$REMOTE_DIR/"
fi
ssh "$HOST" "cd $REMOTE_DIR && docker compose up -d --remove-orphans && docker compose ps --format '{{.Name}} {{.Status}}'"
