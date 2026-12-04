#!/usr/bin/env bash
# Add an Authelia user or change their password, email or groups.
#
#   scripts/authelia-user.sh <username> "<Display Name>" <group>[,<group>...]
#
# Asks for the email (Enter keeps the current one) and the password, hashes the
# password with argon2id and writes the user into the SOPS-encrypted Secret.
# The password is read without echo and only its hash leaves this script; the
# hash and the email are stored encrypted. The person the account belongs to
# should type the password themselves.
#
# The users file is JSON, which is valid YAML for Authelia, so jq can edit it.
# Needs: argon2 (brew install argon2), jq, openssl, sops. Portable to bash 3.2.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ $# -ne 3 ]; then
  echo "usage: $0 <username> \"<Display Name>\" <group>[,<group>...]" >&2
  exit 2
fi
username=$1
display_name=$2
groups=$3

case $username in
  *[!a-z0-9._-]* | "") echo "username: lowercase letters, digits, '.', '_' or '-' only" >&2; exit 2 ;;
esac
command -v argon2 >/dev/null || { echo "argon2 is missing: brew install argon2" >&2; exit 1; }

file=clusters/homelab/manifests/authelia/secrets.sops.yaml
path='["stringData"]["users_database.yml"]'
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

current=$(sops -d --extract "$path" "$file")
current_email=$(printf '%s' "$current" | jq -r --arg u "$username" '.users[$u].email // empty')

if [ -n "$current_email" ]; then
  read -r -p "Email for $username [Enter keeps the current one]: " email
  email=${email:-$current_email}
else
  read -r -p "Email for $username: " email
fi
case $email in
  *@*.*) ;;
  *) echo "Not an email address." >&2; exit 2 ;;
esac

while :; do
  read -r -s -p "Password for $username (at least 12 characters): " password; echo
  read -r -s -p "Repeat it: " password_again; echo
  if [ "$password" != "$password_again" ]; then
    echo "The two passwords differ, try again."
  elif [ ${#password} -lt 12 ]; then
    echo "Too short, try again."
  else
    break
  fi
done
unset password_again

# Same parameters as authentication_backend.file.password in files/configuration.yml.
salt=$(openssl rand -hex 16)
hash=$(printf '%s' "$password" | argon2 "$salt" -id -t 3 -m 16 -p 4 -l 32 -e)
unset password

printf '%s' "$current" \
  | jq --arg u "$username" --arg n "$display_name" --arg e "$email" \
       --arg h "$hash" --arg g "$groups" \
       '.users[$u] = {displayname: $n, email: $e, password: $h, groups: ($g | split(","))}' \
  | jq -Rs . \
  | sops set --value-stdin "$file" "$path"
unset hash current

echo "Saved $username. Commit and push secrets.sops.yaml: ArgoCD restarts Authelia with it."
