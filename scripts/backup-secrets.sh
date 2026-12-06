#!/usr/bin/env bash
# Generate restic's repository password in the SOPS-encrypted Secret
# (clusters/homelab/manifests/backup/secrets.sops.yaml), unless it is already set.
# The same password opens the server's repository and the copy on the Mac.
# Never printed, never written in clear. Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/backup/secrets.sops.yaml
key='["stringData"]["RESTIC_PASSWORD"]'
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

value=$(sops -d --extract "$key" "$file" 2>/dev/null || true)
if [ -n "$value" ] && [ "$value" != REPLACE_ME ]; then
  echo "RESTIC_PASSWORD: already set, kept (changing it locks you out of existing repositories)"
  exit 0
fi
unset value
openssl rand -base64 33 | tr -d '\n' | jq -Rs . | sops set --value-stdin "$file" "$key"
echo "RESTIC_PASSWORD: generated. Commit and push $file."
