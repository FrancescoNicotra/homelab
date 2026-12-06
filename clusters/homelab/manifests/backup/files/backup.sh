#!/bin/sh
# Nightly backup with restic to /repo = /srv/backups/restic on the server, encrypted
# by restic. Two snapshots a night, deduplicated against each other:
#   tag "full"      everything below, Immich's photos included. Undoes mistakes,
#                   bad upgrades, corruption; not a dead disk.
#   tag "critical"  everything except Immich's photos. The admin Mac copies these
#                   snapshots off the server (scripts/backup-mac-pull.sh): the copy
#                   that survives a dead disk. Photos stay on the phones they came
#                   from (docs/runbooks/backup.md).
# Sources, under /data = /srv/k3s-data (read-only):
#   CouchDB's data files    append-only: safe to copy while CouchDB runs
#   Immich's library        photos, and in backups/ the database dumps Immich writes
#                           every night at 02:00 (the database files are never copied)
#   /staging                Amorini's and Authelia's SQLite, copied consistently by
#                           the init container (sqlite-snapshot.py)
# Exits non-zero on any failure: the CronJob's last successful time then stops
# moving, and the backup SLO (slos/backups.yaml) burns.
set -u

export RESTIC_REPOSITORY=/repo RESTIC_CACHE_DIR=/tmp/cache TMPDIR=/tmp
status=0

# Exactly one directory per volume, or the volume was renamed or lost.
one() {
  # shellcheck disable=SC2086 # expand the glob on purpose
  set -- $1
  if [ $# -ne 1 ] || [ ! -d "$1" ]; then
    echo "ERROR: expected one directory, found: $*" >&2
    exit 1
  fi
  echo "$1"
}
couchdb=$(one '/data/*_couchdb_data-couchdb-0') || exit 1
immich=$(one '/data/*_immich_immich-library') || exit 1

# A database dump older than a day means Immich's own backup job stopped:
# the backup would look fine and hold a stale database.
if ! find "$immich/backups" -name 'immich-db-backup-*.sql.gz' -mmin -1560 | grep -q .; then
  echo "ERROR: no Immich database dump younger than 26 h in $immich/backups" >&2
  status=1
fi

run() {
  echo "--> restic $*"
  if ! restic "$@"; then
    echo "ERROR: restic $1 failed" >&2
    status=1
    return 1
  fi
}

# Pulled over SSH by the admin user: the directory is setgid to its group
# (Ansible, roles/k3s), and a group-readable config file tells restic to create
# group-readable files from then on.
# The Mac's restic must also write its lock in locks/ (a shared lock, while it reads).
if ! restic cat config >/dev/null 2>&1; then
  run init || exit 1
fi
chmod -R g+rX /repo
chmod g+w /repo/locks

# Locks left by a run killed halfway (older than 30 minutes): safe, runs never overlap.
restic unlock >/dev/null 2>&1

# A fixed host name: the pod's changes every night, and restic finds the previous
# snapshot by host and paths.
run backup --host homehub --tag full \
  --exclude "$immich/thumbs" --exclude "$immich/encoded-video" \
  /staging "$couchdb" "$immich"
run backup --host homehub --tag critical /staging "$couchdb" "$immich/backups"
# Pruning needs the repository to itself: wait if the Mac is copying.
run forget --retry-lock 15m --host homehub --keep-daily 7 --keep-weekly 4 --keep-monthly 6 --prune
if [ "$(date +%u)" = 7 ]; then
  run check --retry-lock 15m
fi
chmod -R g+rX /repo
chmod g+w /repo/locks

if [ "$status" -eq 0 ]; then
  echo "Backup done."
else
  echo "Backup FAILED: see the errors above." >&2
fi
exit "$status"
