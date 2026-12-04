#!/usr/bin/env bash
# Fill Authelia's random keys in the SOPS-encrypted Secret. Only placeholders
# (REPLACE_ME) are filled: an existing key is never overwritten, because a new
# storage_encryption_key would make the database unreadable.
# The keys go from openssl straight into sops: they are never printed or stored in clear.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/authelia/secrets.sops.yaml
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

for key in session_secret storage_encryption_key reset_password_jwt_secret; do
  path="[\"stringData\"][\"$key\"]"
  if [ "$(sops -d --extract "$path" "$file")" != "REPLACE_ME" ]; then
    echo "$key: already set, kept"
    continue
  fi
  # 64 random bytes, hex: well above Authelia's minimums for every key.
  openssl rand -hex 64 | tr -d '\n' | jq -Rs . | sops set --value-stdin "$file" "$path"
  echo "$key: generated"
done
