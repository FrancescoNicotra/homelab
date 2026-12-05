#!/usr/bin/env bash
# Store the Telegram bot token and chat id in Alertmanager's configuration
# (clusters/homelab/manifests/monitoring/files/alertmanager.sops.yaml).
#
# Before running it:
#   1. In Telegram, talk to @BotFather: /newbot, pick a name; it answers with a token.
#   2. Open the new bot's chat and send it any message (/start): the chat id is
#      read from that message.
#   3. Copy the token to the clipboard.
#
# The token is read from the clipboard (or typed, hidden), checked with Telegram,
# and goes straight into sops: never printed, never written in clear. The
# clipboard is cleared afterwards. Portable to the bash 3.2 shipped with macOS.
set -euo pipefail
cd "$(dirname "$0")/.."

file=clusters/homelab/manifests/monitoring/files/alertmanager.sops.yaml
key='["receivers"][0]["telegram_configs"][0]'
: "${SOPS_AGE_KEY_FILE:=$HOME/.config/sops/age/keys.txt}"
export SOPS_AGE_KEY_FILE

token=$(pbpaste 2>/dev/null | tr -d '[:space:]' || true)
case $token in
  [0-9]*:*) echo "Token read from the clipboard." ;;
  *)
    printf 'Bot token (hidden): '
    IFS= read -rs token
    echo
    ;;
esac
case $token in
  [0-9]*:*) ;;
  *) echo "That does not look like a bot token (digits:letters)." >&2; exit 1 ;;
esac

# The token goes to Telegram in the URL path, as its API requires; curl reads
# the URL from stdin so it never shows in the process list.
api() { printf 'url = "https://api.telegram.org/bot%s/%s"\n' "$token" "$1" | curl -sS -m 20 -K -; }

me=$(api getMe)
if [ "$(printf '%s' "$me" | jq -r .ok)" != true ]; then
  echo "Telegram rejected the token: $(printf '%s' "$me" | jq -r .description)" >&2
  exit 1
fi
echo "Bot: @$(printf '%s' "$me" | jq -r .result.username)"

# The newest private chat that wrote to the bot.
chat_id=$(api getUpdates | jq -r '[.result[]? | (.message // .edited_message) | select(.chat.type == "private") | .chat.id] | last // empty')
if [ -z "$chat_id" ]; then
  echo "No message found: send /start to the bot in Telegram, then run this again." >&2
  exit 1
fi

printf '%s' "$token" | jq -Rs . | sops set --value-stdin "$file" "$key[\"bot_token\"]"
sops set "$file" "$key[\"chat_id\"]" "$chat_id"
unset token chat_id me
printf '' | pbcopy 2>/dev/null || true
echo "Stored in $file (clipboard cleared). Commit and push it."
