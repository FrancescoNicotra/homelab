#!/usr/bin/env bash
# Fill CouchDB's secrets in the SOPS-encrypted Secret. Only missing values or
# placeholders (REPLACE_ME) are filled; an existing value is never overwritten.
# Values go straight into sops: never printed, never stored in clear.
#
# The admin user and password are imported once from the Docker setup on the
# server (~/couchdb/.env, the same file its backup script reads), so Obsidian
# LiveSync keeps its credentials and only the URL changes.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/couchdb/secrets.sops.yaml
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

for key in COUCHDB_USER COUCHDB_PASSWORD; do
  if missing "$key"; then
    # shellcheck disable=SC2029 # $key expands locally on purpose
    value=$(ssh -o BatchMode=yes "$server" "set -a; . ~/couchdb/.env; printf '%s' \"\$$key\"")
    [ -n "$value" ] || { echo "$key: not found on $server" >&2; exit 1; }
    printf '%s' "$value" | store "$key"
    unset value
    echo "$key: imported from $server"
  else
    echo "$key: already set, kept"
  fi
done

for key in COUCHDB_SECRET COUCHDB_ERLANG_COOKIE; do
  if missing "$key"; then
    openssl rand -hex 32 | tr -d '\n' | store "$key"
    echo "$key: generated"
  else
    echo "$key: already set, kept"
  fi
done
