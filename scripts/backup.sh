#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
TS=$(date +%F_%H%M)
DIR=backups/$TS
mkdir -p "$DIR"

docker compose exec -T db sh -c 'mariadb-dump -uroot -p"$MARIADB_ROOT_PASSWORD" --all-databases --single-transaction' | gzip > "$DIR/db.sql.gz"

docker run --rm -v cloakit-wp-infra_wp_data:/data:ro -v "$PWD/$DIR":/backup alpine sh -c "tar czf /backup/wp_data.tar.gz -C /data . && chown $(id -u):$(id -g) /backup/wp_data.tar.gz"

tar czf "$DIR/config.tar.gz" .env docker-compose.yml caddy
chmod 600 "$DIR"/*

if [ -f "$HOME/.restic-pass" ]; then
  export RESTIC_REPOSITORY=rclone:gdrive:cloakit-backups
  export RESTIC_PASSWORD_FILE=$HOME/.restic-pass
  restic backup "$DIR"
  restic forget --group-by host --keep-daily 7 --keep-weekly 4 --prune
fi

find backups -mindepth 1 -maxdepth 1 -type d -mtime +14 -exec rm -rf {} +
echo "OK $DIR"
