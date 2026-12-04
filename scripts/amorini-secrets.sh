#!/usr/bin/env bash
# Fill Amorini's secrets in the SOPS-encrypted Secret. Only missing values or
# placeholders (REPLACE_ME) are filled; an existing value is never overwritten.
#
# VAPID_PRIVATE_KEY is imported once from the systemd setup on the server
# (~/amorini/.env): the browsers' push subscriptions are tied to this key pair,
# so keeping it keeps notifications working. Never printed, never stored in clear.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/amorini/secrets.sops.yaml
server=${HOMEHUB_SSH:-fra@192.168.1.253}
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

missing() {
  local value
  value=$(sops -d --extract "[\"stringData\"][\"$1\"]" "$file" 2>/dev/null || true)
  [ -z "$value" ] || [ "$value" = "REPLACE_ME" ]
}

store() {
  jq -Rs . | sops set --value-stdin "$file" "[\"stringData\"][\"$1\"]"
}

key=VAPID_PRIVATE_KEY
if missing "$key"; then
  # shellcheck disable=SC2029 # $key expands locally on purpose
  value=$(ssh -o BatchMode=yes "$server" "set -a; . ~/amorini/.env; printf '%s' \"\$$key\"")
  [ -n "$value" ] || { echo "$key: not found on $server" >&2; exit 1; }
  printf '%s' "$value" | store "$key"
  unset value
  echo "$key: imported from $server"
else
  echo "$key: already set, kept"
fi
