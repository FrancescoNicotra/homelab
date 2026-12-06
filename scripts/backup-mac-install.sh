#!/usr/bin/env bash
# Install (or update) the launchd job that copies the server's backups to this Mac
# every 6 hours (scripts/backup-mac-pull.sh), then run it once.
#   scripts/backup-mac-install.sh             install or update
#   scripts/backup-mac-install.sh --uninstall remove the job (the copy stays)
# restic's password goes from SOPS into the login Keychain (item "homelab-restic"),
# through stdin: never printed, never in a file or a process list.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

label=homelab.backup-pull
state=$HOME/Library/Application\ Support/homelab
plist=$HOME/Library/LaunchAgents/$label.plist
log=$HOME/Library/Logs/homelab-backup-pull.log
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
if [ "${1:-}" = --uninstall ]; then
  rm -f "$plist" "$state/backup-pull.sh"
  echo "Removed. The copy in ~/Backups/homehub-restic and the Keychain item stay."
  exit 0
fi
command -v restic >/dev/null || { echo "restic not found: brew install restic" >&2; exit 1; }

password=$(sops -d --extract '["stringData"]["RESTIC_PASSWORD"]' clusters/homelab/manifests/backup/secrets.sops.yaml)
[ -n "$password" ] && [ "$password" != REPLACE_ME ] || { echo "No restic password: run scripts/backup-secrets.sh" >&2; exit 1; }
printf 'add-generic-password -U -a homelab -s homelab-restic -l "HomeHub restic" -w "%s"\n' "$password" \
  | security -i >/dev/null
unset password
echo "Password: stored in the login Keychain."

mkdir -p "$state" "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
install -m 0755 scripts/backup-mac-pull.sh "$state/backup-pull.sh"
cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key>
  <array><string>/bin/bash</string><string>$state/backup-pull.sh</string></array>
  <key>StartInterval</key><integer>21600</integer>
  <key>RunAtLoad</key><true/>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>StandardOutPath</key><string>$log</string>
  <key>StandardErrorPath</key><string>$log</string>
</dict>
</plist>
PLIST
plutil -lint "$plist" >/dev/null
launchctl bootstrap "gui/$(id -u)" "$plist"
echo "Installed: $label runs now and every 6 hours. Log: $log"
