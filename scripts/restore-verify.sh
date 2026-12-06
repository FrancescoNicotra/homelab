#!/usr/bin/env bash
# Restore the latest "critical" snapshot on a fresh Ubuntu machine and prove the
# data is usable, not only present: each app's data is opened by the same
# software that wrote it. Prints one line per check and the counts to compare
# with the server. Used by scripts/restore-drill.sh inside a VM; works the same
# on a rebuilt server (docs/runbooks/restore.md).
#
#   sudo RESTIC_PASSWORD_FILE=... scripts/restore-verify.sh <repository> <target dir>
#
# Needs restic, sqlite3, jq and Docker. Run as root: restic then restores the
# files' owners (CouchDB's data belongs to uid 5984, its container's user).
set -euo pipefail

repo=$1
target=$2
couchdb_image=couchdb:3.5.3
postgres_image=ghcr.io/tensorchord/vchord-postgres:pg18-v1.1.1

step() { echo "==> $*"; }

step "restic: restore the latest critical snapshot to $target"
restic -r "$repo" restore latest --tag critical --target "$target"

couchdb=$(echo "$target"/data/*_couchdb_data-couchdb-0)
dump=$(find "$target"/data/*_immich_immich-library/backups -name 'immich-db-backup-*.sql.gz' | sort | tail -1)

step "SQLite: integrity and rows"
for db in "$target"/staging/*.db; do
  check=$(sqlite3 "$db" 'PRAGMA integrity_check;')
  rows=0
  for table in $(sqlite3 "$db" "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%';"); do
    rows=$((rows + $(sqlite3 "$db" "SELECT count(*) FROM \"$table\";")))
  done
  echo "$(basename "$db"): integrity $check, $rows rows"
done

step "CouchDB: start $couchdb_image on the restored files"
docker rm -f drill-couchdb >/dev/null 2>&1 || true
# A throwaway admin for this container only.
couch_password=$(openssl rand -hex 16)
couch_auth="drill:$couch_password"
docker run -d --name drill-couchdb -p 127.0.0.1:5984:5984 \
  -e COUCHDB_USER=drill -e COUCHDB_PASSWORD="$couch_password" \
  -v "$couchdb:/opt/couchdb/data" "$couchdb_image" >/dev/null
for _ in $(seq 60); do curl -fs http://127.0.0.1:5984/_up >/dev/null 2>&1 && break; sleep 2; done
for db in $(curl -fs -u "$couch_auth" http://127.0.0.1:5984/_all_dbs | jq -r '.[] | select(startswith("_") | not)'); do
  echo "couchdb $db: $(curl -fs -u "$couch_auth" "http://127.0.0.1:5984/$db" | jq -r '"\(.doc_count) documents"')"
done
docker rm -f drill-couchdb >/dev/null

step "Immich: load $(basename "$dump") into $postgres_image"
docker rm -f drill-postgres >/dev/null 2>&1 || true
docker run -d --name drill-postgres -e POSTGRES_PASSWORD=drill \
  "$postgres_image" -c shared_preload_libraries=vchord.so >/dev/null
for _ in $(seq 60); do docker exec drill-postgres pg_isready -U postgres >/dev/null 2>&1 && break; sleep 2; done
sleep 3
sql() { docker exec drill-postgres psql -tA -U postgres -d postgres -c "$1"; }
# The dump gives its objects to the database's owner on the server: create those roles.
for role in $(gunzip -c "$dump" | sed -n 's/.* OWNER TO \([a-z_][a-z0-9_]*\);$/\1/p' | sort -u); do
  sql "CREATE ROLE $role" >/dev/null
done
gunzip -c "$dump" | docker exec -i drill-postgres psql -q -v ON_ERROR_STOP=1 -U postgres -d postgres >/dev/null
echo "immich: $(sql "SELECT count(*) FROM information_schema.tables WHERE table_schema = 'public'") tables," \
  "$(sql 'SELECT count(*) FROM "user"') users, $(sql 'SELECT count(*) FROM asset') assets," \
  "$(sql "SELECT count(*) FROM kysely_migrations") migrations"
docker rm -f drill-postgres >/dev/null

step "All checks passed."
