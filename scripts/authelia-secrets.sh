#!/usr/bin/env bash
# Fill Authelia's generated secrets in the SOPS-encrypted Secrets. Only missing
# values or placeholders (REPLACE_ME) are filled: an existing value is never
# overwritten, because a new storage_encryption_key would make the database
# unreadable and a new signing key would log everyone out of the OIDC apps.
# Values go from openssl straight into sops: never printed, never stored in clear.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

authelia=clusters/homelab/manifests/authelia/secrets.sops.yaml
argocd=clusters/homelab/manifests/cluster-config/argocd-oidc.sops.yaml
immich=clusters/homelab/manifests/immich/files/immich-config.sops.yaml
grafana=clusters/homelab/manifests/monitoring/grafana-oidc.sops.yaml
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

# missing <file> <key>: true when the key is absent or still a placeholder.
missing() {
  local value
  value=$(sops -d --extract "[\"stringData\"][\"$2\"]" "$1" 2>/dev/null || true)
  [ -z "$value" ] || [ "$value" = "REPLACE_ME" ]
}

# store <file> <key>: the value comes on stdin.
store() {
  jq -Rs . | sops set --value-stdin "$1" "[\"stringData\"][\"$2\"]"
}

# 64 random bytes, hex: above Authelia's minimum for every key.
for key in session_secret storage_encryption_key reset_password_jwt_secret oidc_hmac_secret; do
  if missing "$authelia" "$key"; then
    openssl rand -hex 64 | tr -d '\n' | store "$authelia" "$key"
    echo "$key: generated"
  else
    echo "$key: already set, kept"
  fi
done

# Signing key for the OIDC tokens (RS256).
if missing "$authelia" oidc_jwk_rs256.pem; then
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 2>/dev/null | store "$authelia" oidc_jwk_rs256.pem
  echo "oidc_jwk_rs256.pem: generated"
else
  echo "oidc_jwk_rs256.pem: already set, kept"
fi

# OIDC client secrets: the clear value for the app, its argon2id digest for
# Authelia. Generated together, so they always match.
digest() {
  argon2 "$(openssl rand -hex 16)" -id -t 3 -m 16 -p 4 -l 32 -e | tr -d '\n'
}

# ArgoCD: the clear value in a Kubernetes Secret.
if missing "$argocd" client_secret || missing "$authelia" oidc_argocd_client_secret_digest; then
  client_secret=$(openssl rand -hex 32)
  printf '%s' "$client_secret" | store "$argocd" client_secret
  printf '%s' "$client_secret" | digest | store "$authelia" oidc_argocd_client_secret_digest
  unset client_secret
  echo "argocd client secret: generated"
else
  echo "argocd client secret: already set, kept"
fi

# Immich: the clear value in its settings file (oauth.clientSecret).
immich_value=$(sops -d --extract '["oauth"]["clientSecret"]' "$immich" 2>/dev/null || true)
if [ -z "$immich_value" ] || [ "$immich_value" = "REPLACE_ME" ] || missing "$authelia" oidc_immich_client_secret_digest; then
  client_secret=$(openssl rand -hex 32)
  printf '%s' "$client_secret" | jq -Rs . | sops set --value-stdin "$immich" '["oauth"]["clientSecret"]'
  printf '%s' "$client_secret" | digest | store "$authelia" oidc_immich_client_secret_digest
  unset client_secret
  echo "immich client secret: generated"
else
  echo "immich client secret: already set, kept"
fi
unset immich_value

# Grafana: the clear value in a Kubernetes Secret, mounted as a file.
if missing "$grafana" client_secret || missing "$authelia" oidc_grafana_client_secret_digest; then
  client_secret=$(openssl rand -hex 32)
  printf '%s' "$client_secret" | store "$grafana" client_secret
  printf '%s' "$client_secret" | digest | store "$authelia" oidc_grafana_client_secret_digest
  unset client_secret
  echo "grafana client secret: generated"
else
  echo "grafana client secret: already set, kept"
fi
