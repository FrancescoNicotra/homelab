# homelab

A self-hosted Ubuntu home server rebuilt as code: Ansible configures the host, k3s runs the apps, ArgoCD keeps the cluster in sync with this repository, and every service has an SLO, a dashboard and an alert that leads to a runbook.

[![lint](https://github.com/FrancescoNicotra/homelab/actions/workflows/lint.yml/badge.svg)](https://github.com/FrancescoNicotra/homelab/actions/workflows/lint.yml)

> **Status:** Phase 4 done on 2026-12-05: Prometheus, Alertmanager, Grafana (login through Authelia), Loki and Grafana Alloy run in k3s; ten alerts and Immich's SLO (Sloth, multi-window burn rate) reach Telegram with a link to their runbook, verified with a test alert ([monitoring](docs/runbooks/monitoring.md), [alerts](docs/runbooks/alerts.md)). Phase 3 (2026-12-05): Immich, Amorini and CouchDB run in k3s behind Authelia, Traefik on 443, Docker and Caddy gone, `scripts/drift-check.sh` finds nothing undefined on the server. Next: Phase 5, backup and restore. See the [roadmap](#roadmap).

## Architecture

```mermaid
flowchart LR
  you[Phone / laptop] -- WireGuard --> host
  subgraph host[homehub · Ubuntu 24.04 · Ansible]
    direction TB
    wg[WireGuard] ~~~ dns[dnsmasq] ~~~ smb[Samba]
    subgraph k3s[k3s · ArgoCD]
      traefik[Traefik + cert-manager] --> apps[Immich · Amorini · CouchDB]
      obs[Prometheus · Grafana · Loki]
    end
  end
  k3s -- pulls main --> gh[(GitHub)]
```

Details, memory budget and the reasoning behind the hybrid split: [docs/architecture.md](docs/architecture.md).
The state of the server before the migration: [docs/inventory.md](docs/inventory.md).

## Rebuild from scratch

_Filled in during Phase 6 with the measured time._

## SLOs

| Service | SLI | Objective (30 days) |
| --- | --- | --- |
| Immich | HTTP requests without 5xx | 99% |
| Backups | Last successful backup younger than 26 h | always |

## Decisions and trade-offs

- **Pull-based GitOps.** CI only lints. ArgoCD inside the cluster pulls `main`, so no deploy credential leaves the house and no port is opened for CI.
- **Hybrid host + k3s.** VPN, DNS and file sharing stay on the host because they are what you use to repair the cluster.
- **k3s, single node.** Same Kubernetes API as production, with a footprint that fits in 5.7 GB of RAM.
- **Two users, one login.** Authelia puts a second factor in front of every app. Full security model: [docs/architecture.md](docs/architecture.md#security-model).
- **Secrets with SOPS + age.** Encrypted in the repository, decrypted only by Ansible on the admin machine and by KSOPS inside ArgoCD.

## Repository layout

```
ansible/            host configuration (inventory, roles, site.yml)
clusters/homelab/   manifests reconciled by ArgoCD (bootstrap/, apps/)
docs/               architecture, inventory, runbooks, postmortems
scripts/            local validation (same checks as CI)
.github/workflows/  lint and validation
```

## Working on it

Requirements on the admin machine: `ansible`, `ansible-lint`, `yamllint`, `kubeconform`, `helm`, `sops`, `age`, `gitleaks`, `pre-commit`, `sloth`.

```bash
export SOPS_AGE_KEY_FILE="$HOME/.config/sops/age/keys.txt"   # private key, never in the repo
pre-commit install
scripts/validate.sh                                          # same checks as CI

cd ansible
ansible-galaxy collection install -r requirements.yml -p collections
ansible-playbook site.yml --check --diff -K                  # dry run (sudo needs a password)
cd .. && scripts/drift-check.sh                              # server vs repository
```

Edit secrets with `sops ansible/group_vars/homehub/secrets.sops.yml`.

## Roadmap

- [x] **Phase 0** Repository, tooling, SOPS, CI. Done when CI is green and gitleaks finds nothing.
- [x] **Phase 1** Ansible foundations: hardening, native WireGuard, host services. Done when a second run reports 0 changes (2026-12-04).
- [x] **Phase 2** k3s + ArgoCD + cert-manager. Done when a commit on `main` changes an app with no manual `kubectl apply` (2026-12-04).
- [x] **Phase 3** Authelia (SSO, 2FA) in front of every app, then migrate Immich, Amorini and CouchDB and remove Docker and Caddy. Done when nothing runs that is not defined here: `scripts/drift-check.sh` passes (2026-12-05).
- [x] **Phase 4** Observability: Prometheus, Grafana, Loki, SLOs with Sloth, Telegram alerts. Done when a test alert reaches Telegram with a runbook link (2026-12-05).
- [ ] **Phase 5** Backups with restic and a timed restore test.
- [ ] **Phase 6** Disaster recovery drill on a clean VM, with the measured time.

## Runbooks and postmortems

- [docs/runbooks/](docs/runbooks/)
- [docs/postmortems/](docs/postmortems/)
