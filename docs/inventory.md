# Inventory: state of the server before the migration

Snapshot taken on **2026-12-03** with read-only commands (`ss`, `systemctl`, `ps`, `lsblk`, config files).
This is the "before" picture: every line here ends up either **codified** in this repository or **decommissioned** with a final backup.

## Hardware and OS

| Item | Value |
| --- | --- |
| Host | `homehub`, 192.168.1.253/24 (static), gateway 192.168.1.1 |
| CPU | AMD Ryzen 3 3250U, 2 cores / 4 threads, x86_64 |
| RAM | 5.7 GiB + 4 GiB swap |
| Disk | NVMe 238 GB: `/boot/efi` 1 GB, `/boot` 2 GB, LVM `ubuntu-vg/ubuntu-lv` 235 GB ext4 (≈50 GB used) |
| OS | Ubuntu 24.04.5 LTS, kernel 6.8, timezone Etc/UTC |
| Access | SSH key-only, `PermitRootLogin no`; `sudo` requires a password |

## Security baseline already in place

- `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`
- UFW enabled (rules to be captured in Phase 1)
- unattended-upgrades enabled (`APT::Periodic::Unattended-Upgrade "1"`)
- fail2ban running (installed from source under `~/server/fail2ban`)

## Services and their fate

| Service | How it runs today | Ports | Decision | Target |
| --- | --- | --- | --- | --- |
| WireGuard (wg-easy v15) | Docker (snap), bridge `10.42.42.0/24` | 51820/udp, 51821 (UI, localhost) | **Keep** | Native `wg-quick` via Ansible, same keys and peer IPs |
| dnsmasq | systemd | 53 on 192.168.1.253 | **Keep** | Ansible role, split-DNS for `*.home.francesconicotra.com` |
| Samba `[video]` | systemd (smbd/nmbd) | 139, 445 | **Keep** | Ansible role, share `/srv/video` (18 GB) |
| DuckDNS | systemd timer + curl script | — | **Keep** | Ansible role, token in SOPS |
| fail2ban / UFW / unattended-upgrades | systemd | — | **Keep** | Ansible `hardening` / `common` roles |
| voice_translator (FastAPI, Whisper, XTTS) | systemd `voice-service`, venv | 8000 | **Removed** (2026-12-05) | Retired by the owner; code archived on the admin machine |
| Amorini (Next.js 16, SQLite) | systemd `amorini`, nvm Node 25 | 3000 (localhost) | **Keep** | k3s Deployment, image on GHCR, SQLite on PVC |
| CouchDB 3.4 ("second brain") | Docker, cron backup 03:15 UTC | 5984 (all interfaces) | **Keep** | k3s StatefulSet behind HTTPS Ingress |
| Immich v2 | Docker Compose, **stopped** (227 MB library) | 2283 | **Keep** | Clean install in k3s (Helm + CloudNativePG) |
| Caddy | systemd | 80, 443, 2019 (admin, localhost) | Remove | Replaced by Traefik |
| PHP portfolio + php-fpm 8.3 | Caddy `:80`, `/var/www/portfolio` | — | Remove | Final archive in `~/backups/decommissioned/` |
| MariaDB | systemd | 3306 (localhost) | Remove | Final dump |
| PostgreSQL 16 | systemd | 5432 (all interfaces) | Remove | Final dump |
| Redis | systemd | 6379 (localhost) | Remove | — |
| snap `postgresql10` | snap | — | Remove | — |
| RedM / txAdmin | systemd `redm` | 30120, 40120 | Remove | Archive `~/redm` |
| Docker (snap) | snap | — | Remove after Phase 3 | k3s brings its own containerd |

## Known conflicts

1. **Ports 80/443**: Caddy held them; Traefik (k3s) needs them. Phase 2 ran Traefik on 8080/8443; Phase 3's cutover (`ansible/decommission-phase3.yml`, then `site.yml`) removes Caddy and moves Traefik to 80/443.
2. **Pod CIDR**: the wg-easy Docker bridge `10.42.42.0/24` overlaps the k3s default pod CIDR `10.42.0.0/16`. It disappears when WireGuard goes native (Phase 1); Phase 2 checks there are no `10.42/16` or `10.43/16` routes before installing k3s.
3. **RAM**: 5.7 GiB for everything. Budget in [architecture.md](architecture.md#memory-budget).

## Decommissioned on 2026-12-04

Run with `ansible/decommission.yml` (backup run, archives checked, then removal run).
Final archives and SHA-256 sums are on the admin machine in `~/Backups/homehub-2026-12-04`, outside this repository (personal data, database credentials).

| Removed | Archive |
| --- | --- |
| RedM / txAdmin, unit `redm` | `redm.tar.gz`, `mariadb-all.sql.gz` (database `vorpv2`) |
| PHP portfolio, php-fpm 8.3, composer | `portfolio.tar.gz`, `postgresql16-all.sql.gz` (`portfolio_db`; also `fastnotedb` with one note, and an empty `admin`) |
| MariaDB, PostgreSQL 16, Redis, snap `postgresql10` | dumps above, `redis.tar.gz`, `snap-postgresql10.tar.gz`, configs in `etc.tar.gz` |
| Users `redm` and `francesco` (never logged in) | `home-redm.tar.gz`, `home-francesco.tar.gz` |
| fail2ban 1.1.1.dev1 installed from source in `/usr/local` (it shadowed the apt package) | not needed: the apt package and the `hardening` role replace it |
| Plain-text copies of secrets: `~/wg-easy.db`, `~/duckdns`, `~/setup-video-share.sh`, an `smb.conf` backup | not needed: the values live in SOPS |

Caddy stays with only the `amorini.home.arpa` site until Phase 3. UFW no longer opens 30120/40120 (RedM) or 3000 (Amorini binds 127.0.0.1 and is reached through Caddy).

## Decommissioned on 2026-12-05 (Phase 3)

Run with `ansible/decommission-phase3.yml` (tags `voice_translator`, then `cutover-backup` and
`cutover-remove`), followed by `site.yml` to move Traefik to 80/443. Archives and SHA-256 sums are on
the admin machine in `~/Backups/homehub-2026-12-05`. `scripts/drift-check.sh` passed right after.

| Removed | Archive |
| --- | --- |
| voice_translator, unit `voice-service`, Whisper model cache | `voice_translator.tar.gz` (code only) |
| Amorini on the host: `~/amorini`, `~/amorini-data`, unit `amorini` | `amorini.tar.gz` (database at the move, code without `node_modules`) |
| CouchDB 3.4 under Docker (`~/couchdb` except `backup.sh` and `.env`, kept until Phase 5) | `couchdb-docker.tar.gz` |
| Old Immich under Docker (`~/server/immich-app`: database dumps and thumbnails, no originals) | `immich-docker.tar.gz` |
| Docker snap, wg-easy compose file | `docker.tar.gz` (also holds the image layers: deletable) |
| Caddy and its local CA certificate, `amorini.home.arpa` in dnsmasq | `caddy.tar.gz` |
| Root cron job and script that still dumped the RedM database every night; failed unit `redm` | `redm-leftovers.tar.gz` |
