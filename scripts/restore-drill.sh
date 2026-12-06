#!/usr/bin/env bash
# Timed restore drill: a fresh Ubuntu 24.04 VM (Multipass), the copy of the
# backups on this Mac, and scripts/restore-verify.sh to restore and open every
# app's data. Prints the time from an empty VM to verified data, the number in
# docs/runbooks/restore.md. Deletes the VM at the end (KEEP=1 keeps it).
#
#   scripts/restore-drill.sh
#
# Needs Multipass (brew install --cask multipass) and the Mac copy
# (scripts/backup-mac-install.sh). Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

vm=restore-drill
repo=${HOMEHUB_MAC_REPO:-$HOME/Backups/homehub-restic}
[ -f "$repo/config" ] || { echo "No copy in $repo: run scripts/backup-mac-install.sh" >&2; exit 1; }

start=$(date +%s)
elapsed() { local s=$(($(date +%s) - start)); printf '%dm%02ds' $((s / 60)) $((s % 60)); }
step() { echo "==> [$(elapsed)] $*"; }

step "VM: Ubuntu 24.04, 2 CPUs, 4 GB, 20 GB"
multipass delete --purge "$vm" >/dev/null 2>&1 || true
multipass launch 24.04 --name "$vm" --cpus 2 --memory 4G --disk 20G

step "VM: install restic, sqlite3, jq, Docker"
multipass exec "$vm" -- sudo bash -c \
  'export DEBIAN_FRONTEND=noninteractive; apt-get update -qq && apt-get install -y -qq restic sqlite3 jq docker.io >/dev/null'

step "VM: copy the backup repository from this Mac"
multipass transfer --recursive "$repo" "$vm:/home/ubuntu/repo"
multipass transfer scripts/restore-verify.sh "$vm:/home/ubuntu/restore-verify.sh"
# The password: from the Keychain into a file only root can read in the VM.
security find-generic-password -a homelab -s homelab-restic -w \
  | multipass exec "$vm" -- sudo bash -c 'umask 077; cat > /root/restic-password'

step "VM: restore and verify"
multipass exec "$vm" -- sudo RESTIC_PASSWORD_FILE=/root/restic-password \
  bash /home/ubuntu/restore-verify.sh /home/ubuntu/repo /restore

step "Done: from an empty VM to verified data in $(elapsed)"
if [ "${KEEP:-}" = 1 ]; then
  echo "VM kept: multipass shell $vm; delete it with multipass delete --purge $vm"
else
  multipass delete --purge "$vm"
fi
