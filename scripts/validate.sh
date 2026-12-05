#!/usr/bin/env bash
# Run the same checks as CI (.github/workflows/lint.yml) on the local machine.
# Read-only: it never touches the server or the cluster.
# Portable to the bash 3.2 shipped with macOS (no mapfile).
set -euo pipefail
cd "$(dirname "$0")/.."

echo "==> yamllint"
yamllint --strict .

echo "==> ansible-lint"
# --force: brew's "ansible" bundle already ships these collections, so a plain install
# is a no-op, but ansible-lint runs on its own ansible-core and cannot see them.
(
  cd ansible
  if [ ! -d collections/ansible_collections/community/general ] \
    || [ ! -d collections/ansible_collections/kubernetes/core ]; then
    ansible-galaxy collection install -r requirements.yml -p collections --force >/dev/null
  fi
  ansible-lint
)

echo "==> kubeconform (plain manifests under clusters/)"
manifests=$(find clusters -type f \( -name '*.yaml' -o -name '*.yml' \) \
  ! -name '*.sops.*' ! -name 'kustomization.yaml' ! -name 'values*.yaml' ! -path '*/files/*')
if [ -n "$manifests" ]; then
  # shellcheck disable=SC2086 # word splitting is intended: paths contain no spaces
  kubeconform -strict -summary -ignore-missing-schemas \
    -schema-location default \
    -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
    $manifests
else
  echo "no manifests yet"
fi

echo "==> SLO rules match slos/ (Sloth)"
if command -v sloth >/dev/null; then
  scripts/slo-generate.sh --check
else
  echo "sloth not installed: skipped"
fi

echo "==> SOPS files are encrypted"
sops_files=$(git ls-files --cached --others --exclude-standard -- '*.sops.yml' '*.sops.yaml' ':!:.sops.yaml')
if [ -n "$sops_files" ]; then
  # shellcheck disable=SC2086
  scripts/check-sops-encrypted.sh $sops_files
fi

echo "==> gitleaks"
gitleaks dir --no-banner --redact .
if git rev-parse --verify -q HEAD >/dev/null; then
  gitleaks git --no-banner --redact .
fi

echo "All checks passed."
