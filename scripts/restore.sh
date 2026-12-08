#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
DIR=${1:?usage: restore.sh backups/YYYY-MM-DD_HHMM}

docker compose up -d db
sleep 15
gunzip -c "$DIR/db.sql.gz" | docker compose exec -T db sh -c 'mariadb -uroot -p"$MARIADB_ROOT_PASSWORD"'

docker compose stop wordpress
docker run --rm -v cloakit-wp-infra_wp_data:/data -v "$PWD/$DIR":/backup alpine sh -c 'rm -rf /data/* /data/.[!.]* 2>/dev/null; tar xzf /backup/wp_data.tar.gz -C /data'

docker compose up -d
echo "RESTORED $DIR"
