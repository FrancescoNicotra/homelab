#!/usr/bin/env bash
# Copy the server's "critical" restic snapshots (everything except Immich's
# photos) to a repository on this Mac: the copy that survives the server's disk.
# Run every 6 hours by launchd, installed by scripts/backup-mac-install.sh, which
# copies this file out of ~/Documents (launchd jobs may not read it there).
#
# Pull, not push: the Mac reaches the server over SSH as the admin user, which
# reads /srv/backups/restic (setgid group, roles/k3s); the server holds no key to
# the Mac. Works at home or over the VPN; when the server is unreachable it waits
# for the next run, and a notification appears when the copy is 3 days old.
# The password comes from the login Keychain. Portable to macOS's bash 3.2.
set -uo pipefail
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"

server=${HOMEHUB_SSH:-fra@192.168.1.253}
repo=${HOMEHUB_MAC_REPO:-$HOME/Backups/homehub-restic}
state=$HOME/Library/Application\ Support/homelab
marker=$state/backup-pull.last-success
stale_days=3

export RESTIC_PASSWORD_COMMAND="security find-generic-password -a homelab -s homelab-restic -w"
export RESTIC_FROM_PASSWORD_COMMAND=$RESTIC_PASSWORD_COMMAND
ssh_cmd="ssh -o BatchMode=yes -o ConnectTimeout=15 -o ServerAliveInterval=30 $server"
from=(--from-repo "sftp:$server:/srv/backups/restic" -o "sftp.command=$ssh_cmd -s sftp")

log() { echo "$(date '+%F %T') $*"; }
notify() { osascript -e "display notification \"$1\" with title \"HomeHub backup\"" 2>/dev/null || true; }

pull() {
  if ! $ssh_cmd true 2>/dev/null; then
    log "server unreachable: next try in 6 hours"
    return 1
  fi
  mkdir -p "$(dirname "$repo")"
  if [ ! -f "$repo/config" ]; then
    log "creating $repo"
    # Same chunker parameters as the server's repository: the copy deduplicates.
    restic -r "$repo" init --copy-chunker-params "${from[@]}" || return 1
  fi
  log "copying the critical snapshots"
  restic -r "$repo" copy --retry-lock 10m "${from[@]}" --host homehub --tag critical || return 1
  restic -r "$repo" forget --host homehub --tag critical \
    --keep-daily 7 --keep-weekly 4 --keep-monthly 12 --prune || return 1
  mkdir -p "$state" && touch "$marker"
  log "done: $(restic -r "$repo" snapshots --tag critical --json | jq length) snapshots on this Mac"
}

if ! pull; then
  log "pull FAILED or skipped"
fi

# Age of the last good copy, whatever happened this time.
if [ ! -f "$marker" ] || [ -n "$(find "$marker" -mtime +"$stale_days")" ]; then
  log "WARNING: the copy on this Mac is older than $stale_days days"
  notify "The copy of the server's backups on this Mac is older than $stale_days days: see docs/runbooks/backup.md."
fi
