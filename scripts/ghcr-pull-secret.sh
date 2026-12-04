#!/usr/bin/env bash
# Store the GitHub token the cluster uses to pull private images from GHCR.
# Create it at https://github.com/settings/tokens/new: classic token, only the
# scope read:packages, with an expiration date. Copy it, then run this script:
# it reads the token from the clipboard (or asks for it, hidden), writes the
# encrypted pull Secret and clears the clipboard. The token is never printed.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/amorini/pull-secret.sops.yaml
user=${GHCR_USER:-FrancescoNicotra}
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

token=$(pbpaste 2>/dev/null | tr -d '[:space:]' || true)
case "$token" in
  ghp_*) echo "Token read from the clipboard." ;;
  *) read -rsp "GitHub token (input hidden): " token; echo ;;
esac
case "$token" in
  ghp_*) ;;
  *) echo "Not a classic GitHub token (ghp_...)." >&2; exit 1 ;;
esac

# Check it before storing: it must be able to list the amorini image's tags.
bearer=$(curl -s -u "$user:$token" \
  "https://ghcr.io/token?scope=repository:francesconicotra/amorini:pull" | jq -r '.token // empty')
code=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $bearer" \
  https://ghcr.io/v2/francesconicotra/amorini/tags/list)
unset bearer
[ "$code" = 200 ] || { echo "GHCR refused the token (HTTP $code): scope read:packages? image pushed yet?" >&2; exit 1; }

auth=$(printf '%s:%s' "$user" "$token" | base64 | tr -d '\n')
jq -cn --arg auth "$auth" '{auths: {"ghcr.io": {auth: $auth}}}' \
  | jq -Rs . | sops set --value-stdin "$file" '["stringData"][".dockerconfigjson"]'
unset token auth
printf '' | pbcopy 2>/dev/null || true
echo "Pull secret stored in $file; clipboard cleared. Commit and push it."
