# Immich

Photos and videos. URL: `https://immich.home.francesconicotra.com:8443` (port 8443 until
Phase 3's cutover); the mobile app uses the same address (through the VPN outside home).

| What | Where |
| --- | --- |
| Manifests (server, machine learning, Valkey, volumes, ingress) | `clusters/homelab/manifests/immich` |
| Database: PostgreSQL 18 + VectorChord, run by CloudNativePG | `clusters/homelab/manifests/immich/database.yaml`; operator in `clusters/homelab/apps/cloudnative-pg.yaml` |
| Settings (OAuth, jobs, external domain) | `clusters/homelab/manifests/immich/files/immich-config.sops.yaml`: readable, only `oauth.clientSecret` encrypted |
| OIDC client on the Authelia side | `immich` in `clusters/homelab/manifests/authelia/files/configuration.yml`, secrets by `scripts/authelia-secrets.sh` |
| Photos, thumbnails, encoded videos | PVC `immich/immich-library`, under `/srv/k3s-data` on the host |
| Database files | PVC `immich/immich-database-1` |

## Login

No Authelia middleware in front: the mobile app and API keys talk to the API directly.
Immich's own login offers *Login with Authelia* (OpenID Connect, password and second
factor, groups `admins` and `family`); accounts are created at the first login
(`autoRegister`). An existing account with the same email is linked instead.

Settings come from the file above (`IMMICH_CONFIG_FILE`): the web UI shows them
read-only. To change one, edit the file (`sops` for the client secret, any editor for the
rest), commit and push; the Secret's hash changes and the server restarts.

## Upgrade

Set the same new tag on `immich-server` and `immich-machine-learning`, after reading the
release notes (database requirements: PostgreSQL < 20, VectorChord < 2.0 for v3.4). A
new VectorChord means a new `vchord-scratch` image in `database.yaml`.

## Checks

| Check | Command | Healthy |
| --- | --- | --- |
| Pods | `kubectl --kubeconfig ~/.kube/homehub.yaml -n immich get pods` | all `Running` |
| Database | `kubectl --kubeconfig ~/.kube/homehub.yaml -n immich get cluster` | `Cluster in healthy state` |
| Version | `curl -s https://immich.home.francesconicotra.com:8443/api/server/version` | the deployed version |
| Login | `curl -s https://immich.home.francesconicotra.com:8443/api/server/features \| jq .oauth` | `true` |

## Memory

Measured right after the first start (2026-12-05): server 1.2 GB (the one-time import of
reverse-geocoding data), database 0.6 GB including page cache, machine learning 0.15 GB
with no model loaded (models unload after 300 s idle). To re-measure: `kubectl top pods -n immich`.

## Backups

Not yet: Phase 5 adds restic for the library and a database dump.
