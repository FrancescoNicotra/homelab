#!/usr/bin/env bash
# Run restic on the copy on this Mac, or with --server on the server's repository
# over SSH, with the password from the login Keychain (scripts/backup-mac-install.sh).
#   scripts/restic-mac.sh snapshots
#   scripts/restic-mac.sh restore latest --tag critical --target ~/restore-test
#   scripts/restic-mac.sh --server snapshots
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail

server=${HOMEHUB_SSH:-fra@192.168.1.253}
export RESTIC_PASSWORD_COMMAND="security find-generic-password -a homelab -s homelab-restic -w"
command -v restic >/dev/null || { echo "restic not found: brew install restic" >&2; exit 1; }

if [ "${1:-}" = --server ]; then
  shift
  exec restic -r "sftp:$server:/srv/backups/restic" \
    -o "sftp.command=ssh -o BatchMode=yes $server -s sftp" "$@"
fi
exec restic -r "${HOMEHUB_MAC_REPO:-$HOME/Backups/homehub-restic}" "$@"
