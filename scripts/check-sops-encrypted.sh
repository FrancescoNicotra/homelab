#!/usr/bin/env bash
# Fail if any file passed as argument is named *.sops.y(a)ml but is not SOPS-encrypted.
set -euo pipefail
status=0
for f in "$@"; do
  if ! grep -q '^sops:' "$f" || ! grep -q 'ENC\[' "$f"; then
    echo "NOT ENCRYPTED: $f  (run: sops encrypt -i $f)" >&2
    status=1
  fi
done
exit $status
