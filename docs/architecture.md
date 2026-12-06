# Architecture

## Target design: hybrid host + k3s

```mermaid
flowchart LR
  subgraph Internet
    phone[Phone / laptop<br/>on the road]
    le[Let's Encrypt]
    cf[Cloudflare DNS API]
    gh[GitHub<br/>homelab repo]
  end

  subgraph LAN[Home LAN 192.168.1.0/24]
    subgraph host[homehub · Ubuntu 24.04 · managed by Ansible]
      wg[WireGuard<br/>:51820/udp]
      dns[dnsmasq<br/>split-DNS]
      smb[Samba<br/>/srv/video]
      subgraph k3s[k3s single node · managed by ArgoCD]
        argo[ArgoCD]
        traefik[Traefik<br/>:80 / :443]
        cm[cert-manager]
        immich[Immich + CNPG]
        amorini[Amorini]
        couch[CouchDB]
        obs[Prometheus · Grafana<br/>Loki · Alloy]
        restic[restic CronJob]
      end
    end
  end

  phone -- VPN --> wg --> traefik
  traefik --> immich & amorini & couch & obs
  argo -- pull every 3 min --> gh
  cm -- DNS-01 TXT --> cf
  cm --> le
```

## Why this split

| Layer | Runs | Reason |
| --- | --- | --- |
| Host (Ansible) | WireGuard, dnsmasq, Samba, fail2ban, UFW, DuckDNS | These are what you use to **repair** the cluster. If the VPN lived inside k3s, a broken cluster would lock you out. |
| k3s (ArgoCD) | Immich, Amorini, CouchDB, observability, backups | Stateless or volume-backed web apps: the use case Kubernetes is good at. Declarative, self-healing, and the same API as production clusters. |

## GitOps in pull mode

CI on GitHub only lints and validates. It never deploys to the house.
ArgoCD, running inside the cluster, pulls `main` and reconciles.
No deploy credentials leave the cluster and no inbound port is opened for CI.

## TLS without exposing anything

Internal hostnames live under `*.home.francesconicotra.com`.
- dnsmasq resolves them to 192.168.1.253 for LAN and VPN clients.
- cert-manager proves ownership with a DNS-01 TXT record through the Cloudflare API, so Let's Encrypt certificates are valid on every device.
- No public A record and no open port are needed.

## Security model

Goal: every service and every byte of data is reachable only by two people, the admin and their partner.
Defence is layered, so a mistake in one layer does not expose the data.

| Layer | Control | Status |
| --- | --- | --- |
| Internet edge | The router forwards only 51820/udp (WireGuard). WireGuard drops unauthenticated packets silently, so the server is invisible to scanners. | Verified 2026-12-04: 51820/udp is the only port forward (router config is manual, outside this repo) |
| VPN | One WireGuard peer per device; keys in SOPS. A lost phone is revoked by deleting its peer and re-running the playbook. | Phase 1 (`wireguard` role) |
| Home LAN | Treated as **trusted** (decision 2026-12-03): devices on the home network reach SSH (key only), Samba (password, `valid users`) and the web apps, which still require a login. | In place |
| Host firewall | UFW default deny; every open port is listed with a reason in `roles/hardening`. Docker-published ports bypass UFW: CouchDB's 5984 was the last one, closed on 2026-12-04 when CouchDB moved into k3s. Ports published by k3s (Traefik) are DNAT-ed to pods and bypass UFW the same way: only Traefik publishes ports, and the router keeps them off the internet. | Done |
| Identity | **Authelia** in front of every web app: two users, passkey or TOTP second factor. Immich, Grafana and ArgoCD log in through OIDC; apps without their own login (Prometheus) sit behind forward-auth. Admin tools allowed only to the `admins` group. | Phase 2 |
| Admin access | SSH key only, no root login, `MaxAuthTries 3`, fail2ban; `sudo` needs a password. The partner gets app accounts, never a shell. | Done (Phase 1) |
| Transport | HTTPS everywhere (Let's Encrypt via DNS-01), WireGuard on the wire. | Phase 2 |
| Data at rest | App data on a LUKS volume unlocked at boot by the TPM2 chip: protects a disk removed from the machine, not the whole machine stolen. Backups encrypted by restic. | Phase 3 (volume), Phase 5 (backups) |
| Repository | Public, but no secrets (SOPS with a post-quantum age key, gitleaks in pre-commit and CI) and no personal data. | Done |

## Memory budget

| Component | Estimate |
| --- | --- |
| OS, systemd services, Samba, dnsmasq, WireGuard | ~0.5 GB |
| k3s (server + containerd) | ~0.7 GB |
| ArgoCD (no Dex, no notifications) | ~0.4 GB |
| Authelia (file-based users, SQLite) | ~0.1 GB |
| Immich server + CNPG Postgres + Valkey + ML (lazy unload) | ~1.0–1.5 GB |
| Prometheus (7d retention) + Grafana + Alertmanager + Loki + Alloy | ~1.1 GB |
| Amorini + CouchDB | ~0.3 GB |
| **Total (steady state)** | **~4.1–4.6 GB of 5.7 GB** |

kubelet runs with `system-reserved`, `kube-reserved` and eviction thresholds, so memory pressure evicts low-priority pods instead of freezing the node.

Measured on 2026-12-05, two minutes after a reboot, before Phase 4: 3.6 GiB used, 2.1 GiB
available, no swap. Largest processes: k3s server 1.2 GiB, Immich server 0.9 GiB (`kubectl top`),
ArgoCD controller 0.2 GiB. Pod memory requests: 2.0 of 4.0 GiB allocatable. Phase 4's
components request ~0.8 GiB and are limited to ~3 GiB in total.

Measured on 2026-12-05 with Phase 4 running: 0.7 GiB available, 0.3 GiB of swap used.
Prometheus 570 Mi (before the dropped API server series leave its head), Grafana 504 Mi
(with its two sidecars), Loki 95 Mi, Alloy 113 Mi. Tight: re-measure, and trim Grafana or
ArgoCD's controller if `HostMemoryLow` fires.

## Decisions log

| Date | Decision | Alternatives considered |
| --- | --- | --- |
| 2026-12-03 | Hybrid host + k3s scope | Everything in k3s: rejected (RAM, VPN lock-out risk) |
| 2026-12-03 | Native WireGuard instead of wg-easy | wg-easy keeps peers in a UI database, not in code |
| 2026-12-03 | Let's Encrypt via Cloudflare DNS-01 | Self-signed CA on `home.arpa`: every device would need the root CA |
| 2026-12-03 | Immich clean install | Migrating the 227 MB library was not worth the risk |
| 2026-12-03 | Keep Ubuntu 24.04 LTS | Reinstall: no USB stick, and nothing to gain (supported to 2029) |
| 2026-12-03 | Grafana Alloy instead of Promtail | Promtail reached end of life |
| 2026-12-03 | Home LAN treated as trusted; apps still behind login | VPN-only access even at home: stronger, rejected for convenience |
| 2026-12-03 | Authelia (SSO + 2FA) for both users | Per-app logins: no second factor where the app lacks one |
| 2026-12-03 | CouchDB LAN exposure fixed in Phase 3, not before | Immediate DOCKER-USER rule: rejected, it is password-protected meanwhile |
| 2026-12-03 | LUKS data volume unlocked by TPM2, no boot PIN | TPM2 + PIN: protects a stolen machine, but every reboot waits for a human |
| 2026-12-03 | Post-quantum age key (ML-KEM-768 + X25519 hybrid) for SOPS | Classic X25519: smaller and widely supported, but not quantum-resistant. Every tool that decrypts (Ansible, KSOPS in ArgoCD) must ship a SOPS/age version that understands `age1pq1` recipients. |
| 2026-12-04 | Public DNS-only record `*.home.francesconicotra.com` → 192.168.1.253 for LAN devices | Router hands out dnsmasq as DNS: keeps the record private, but the whole house loses DNS when the server is down |
| 2026-12-04 | One wildcard certificate in Traefik's default TLS store | One certificate per service: every service name would appear in Certificate Transparency logs |
| 2026-12-04 | Separate post-quantum age key for the cluster (KSOPS), added as a second recipient only for `clusters/**` | Give ArgoCD the admin key: a compromised cluster would also expose the Ansible secrets |
| 2026-12-04 | k3s from the release binary with checksum, unit file in the role | Official install script: convenient, but runs code fetched at install time and hides what changes |
| 2026-12-04 | Traefik on 8080/8443 until Phase 3 | Stop Caddy first: Amorini would be down until it moves into k3s |
| 2026-12-04 | Authelia from plain manifests (Deployment, SQLite on a PVC, file users backend) | The official Helm chart: 3,700 lines of values for one pod with two users |
| 2026-12-04 | Authelia one-time codes written to a file on the PVC, read with `kubectl exec` | SMTP through a mail provider: one more credential to keep, for codes needed only when registering a device |
| 2026-12-04 | Password hashes made on the admin machine by `scripts/authelia-user.sh` (argon2 reference CLI), stored with SOPS | Self-service password change in Authelia: the users file would live outside git |
| 2026-12-04 | ArgoCD login through Authelia (OIDC), only the `admins` group, local `admin` disabled after the first SSO login | Forward-auth in front of ArgoCD: protects the UI but breaks the API and keeps a second password |
| 2026-12-04 | CouchDB without Authelia: its own login, admin-only databases, a NetworkPolicy that admits only Traefik | Forward-auth: LiveSync uses basic auth and cannot follow a login page |
| 2026-12-04 | CouchDB data moved by replication into a fresh 3.5 server, same admin credentials | Copy the data directory: ties the new server to the old version's files |
| 2026-12-04 | Amorini image private on GHCR, pulled with a read-only classic token in SOPS; new versions deployed by bumping the tag in git | Public image: exposes the app's code. ArgoCD Image Updater: one more component for a rarely updated app |
| 2026-12-04 | Amorini image for linux/amd64 only (deviation from the plan's multi-arch) | amd64 + arm64: Next.js bundles only the build platform's native binaries, so arm64 needs an emulated build and doubles the 500 MB of free storage. Revisit for the Phase 6 drill on the Mac |
| 2026-12-04 | Amorini's database migrations applied by the app at start (`instrumentation.ts`) | A manual `drizzle-kit migrate` after each deploy: drizzle-kit is not in the image, and a forgotten step breaks the app |
| 2026-12-05 | voice_translator retired at the owner's request; code archived on the admin machine | Keep it on the host behind Traefik, as planned: RAM and attack surface for an unused app |
| 2026-12-05 | Immich from plain manifests (server, machine learning, Valkey), v3.4.2 | The official chart (planned): its default image lags (v3.2), it would need Helm inside kustomize or a second source, and its config Secret could not carry KSOPS's hash |
| 2026-12-05 | Immich behind its own login with OIDC to Authelia, no forward-auth | Forward-auth: the mobile app and API keys cannot pass a login page |
| 2026-12-05 | Immich settings in a file where SOPS encrypts only `oauth.clientSecret` | All settings in an encrypted Secret: unreadable diffs. Settings in the web UI: not as code |
| 2026-12-05 | Traefik on 80/443 after Caddy is removed; port 80 only redirects to HTTPS; 600 s read timeout on 443 | Keep 8443: every URL carries a port. Default 60 s timeout: large Immich uploads over the VPN fail |
| 2026-12-05 | CPU governor set through sysfs by a unit in `roles/common` | The hand-made `cpupower` unit: breaks when the linux-tools package of a new kernel is missing |
| 2026-12-05 | `scripts/drift-check.sh` compares sockets, running services, failed units and cron with an allowlist in the script, Ubuntu's own services included and labelled | Compare with a fresh Ubuntu image: needs a second machine and still flags the same base services |
| 2026-12-05 | Grafana Alloy ships the logs (pod files and the host journal), not Promtail (deviation from the plan) | Promtail: end of life since March 2026 |
| 2026-12-05 | Loki and Grafana charts from `grafana-community` | `grafana/loki` and `grafana/grafana`: no longer updated there |
| 2026-12-05 | kube-prometheus-stack's default alerts off, recording rules kept; ten alerts of our own, each with a runbook | The ~150 default alerts: most have no action on one node, and the plan wants a runbook for each |
| 2026-12-05 | SLO rules generated with the Sloth CLI and committed; `validate.sh` checks they are current | Sloth's controller: one more pod for rules that change a few times a year |
| 2026-12-05 | Grafana: login through Authelia (OIDC, admins only), no PVC; dashboards and datasources as code | Forward-auth: Grafana would still show its own login. A PVC: nothing in Grafana's database is worth keeping |
| 2026-12-05 | Alertmanager's configuration in a file where SOPS encrypts only the Telegram token and chat id | The whole configuration encrypted: unreadable routing in reviews |
| 2026-12-05 | Backup SLO (last success < 26 h) moves to Phase 5 with the backup job | Define it now: the metric does not exist yet, so the alert would fire or stay silent forever |
| 2026-12-05 | API server metrics not scraped, neither from the apiserver nor from the kubelet endpoint (k3s serves them there too) | Keep them: ~125k of 141k series, most of Prometheus' memory, and no alert or dashboard we use needs them |
| 2026-12-05 | node-exporter runs without AppArmor confinement (still non-root, read-only, no capabilities) | containerd's default profile blocks D-Bus, so no host unit states; a root textfile job instead: more code, more privilege |
| 2026-12-06 | restic on the server's disk (everything) plus a copy pulled by the admin Mac every 6 hours (everything except Immich's photos) | Cloud object storage (Oracle, Backblaze B2, R2): free at this size, but one more account; the owner chose the Mac for now. Push from the server to the Mac: the server would hold a key to the Mac, and the Mac sleeps at 03:30. Photos keep their originals on the phones |
| 2026-12-06 | One CronJob reads every volume from the host path `/srv/k3s-data`, read-only, as root with only `DAC_READ_SEARCH` | One job per namespace mounting its volume: several jobs, schedules and secrets for one task. A host timer from Ansible: outside GitOps, and logs and metrics need wiring |
| 2026-12-06 | Immich's database saved through Immich's own nightly dumps; SQLite copied with the backup API; CouchDB's files copied live | Copy Postgres' files: inconsistent while it runs. A second dump job with `pg_dump`: duplicates what Immich does and must match its restore procedure |
| 2026-12-06 | Backup SLI from kube-state-metrics (`kube_cronjob_status_last_successful_time`), not a textfile metric or Pushgateway (deviation from the plan) | Textfile: a host directory and a root writer. Pushgateway: one more pod. The CronJob's status already says when it last succeeded, and the job fails on any error. The Mac's copy is not in Prometheus: it notifies on the Mac when 3 days old |
| 2026-12-06 | The Mac pulls as the admin user over SSH; the server's repository is `root:fra`, setgid, group-readable | A dedicated read-only user: one more account and key for the same data, already encrypted by restic |
| 2026-12-06 | SQLite copied by size-and-mtime-stable file copy, then checked and written out with the backup API | SQLite's backup API on the live file: WAL databases cannot be opened from a read-only mount |
| 2026-12-06 | Restore drill on a throwaway Multipass VM, timed by a script (`scripts/restore-drill.sh`); the CouchDB-to-R2 cron retired | A manual restore: not repeatable. Keep the R2 job: a second, unmonitored backup of one app |
