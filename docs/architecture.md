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
      voice[voice_translator<br/>systemd :8000]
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
  traefik -. EndpointSlice .-> voice
  argo -- pull every 3 min --> gh
  cm -- DNS-01 TXT --> cf
  cm --> le
```

## Why this split

| Layer | Runs | Reason |
| --- | --- | --- |
| Host (Ansible) | WireGuard, dnsmasq, Samba, fail2ban, UFW, DuckDNS | These are what you use to **repair** the cluster. If the VPN lived inside k3s, a broken cluster would lock you out. |
| Host (Ansible) | voice_translator | Whisper + XTTS spike to several GB of RAM on a CPU-only box. Inside k3s it would push the node into memory pressure and get Prometheus or Immich evicted. It is still exposed and monitored through the cluster. |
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

## Memory budget

| Component | Estimate |
| --- | --- |
| OS, systemd services, Samba, dnsmasq, WireGuard | ~0.5 GB |
| k3s (server + containerd) | ~0.7 GB |
| ArgoCD (no Dex, no notifications) | ~0.4 GB |
| Immich server + CNPG Postgres + Valkey + ML (lazy unload) | ~1.0–1.5 GB |
| Prometheus (7d retention) + Grafana + Alertmanager + Loki + Alloy | ~1.1 GB |
| Amorini + CouchDB | ~0.3 GB |
| **Total (steady state)** | **~4.0–4.5 GB of 5.7 GB** |
| voice_translator (host, outside the budget) | 0.4 GB idle, several GB while running a job |

kubelet runs with `system-reserved`, `kube-reserved` and eviction thresholds, so a voice_translator spike evicts low-priority pods instead of freezing the node.

## Decisions log

| Date | Decision | Alternatives considered |
| --- | --- | --- |
| 2026-12-03 | Hybrid host + k3s scope | Everything in k3s: rejected (RAM, VPN lock-out risk) |
| 2026-12-03 | Native WireGuard instead of wg-easy | wg-easy keeps peers in a UI database, not in code |
| 2026-12-03 | Let's Encrypt via Cloudflare DNS-01 | Self-signed CA on `home.arpa`: every device would need the root CA |
| 2026-12-03 | Immich clean install | Migrating the 227 MB library was not worth the risk |
| 2026-12-03 | Keep Ubuntu 24.04 LTS | Reinstall: no USB stick, and nothing to gain (supported to 2029) |
| 2026-12-03 | Grafana Alloy instead of Promtail | Promtail reached end of life |
| 2026-12-03 | Post-quantum age key (ML-KEM-768 + X25519 hybrid) for SOPS | Classic X25519: smaller and widely supported, but not quantum-resistant. Every tool that decrypts (Ansible, KSOPS in ArgoCD) must ship a SOPS/age version that understands `age1pq1` recipients. |
