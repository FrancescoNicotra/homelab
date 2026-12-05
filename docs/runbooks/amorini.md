# Amorini

The couple's shared app (events, expenses, groceries, push notifications): Next.js with SQLite.
URL: `https://amorini.home.francesconicotra.com:8443` (port 8443 until Phase 3's cutover),
behind Authelia (password and second factor), then Amorini's own login.

| What | Where |
| --- | --- |
| Code, Dockerfile, image workflow | repository `FrancescoNicotra/amorini` (private) |
| Image | `ghcr.io/francesconicotra/amorini:sha-<commit>`, private, built on every push to `main` |
| Manifests | `clusters/homelab/manifests/amorini` |
| VAPID private key (Web Push) | `clusters/homelab/manifests/amorini/secrets.sops.yaml`, imported by `scripts/amorini-secrets.sh` |
| Token to pull the image | `clusters/homelab/manifests/amorini/pull-secret.sops.yaml`, written by `scripts/ghcr-pull-secret.sh` |
| Database | PVC `amorini/amorini-data` (`/data/amorini.db`), under `/srv/k3s-data` on the host |

## Deploy a new version

1. Push to `main` in the amorini repository; the `image` workflow builds and pushes
   `sha-<short commit>` and deletes all but the last 3 tagged images (free plan: 500 MB).
2. Set `newTag` in `clusters/homelab/manifests/amorini/kustomization.yaml` to that tag,
   commit and push. ArgoCD replaces the pod (Recreate: a few seconds of downtime).

Schema changes need no manual step: the image sets `DB_MIGRATE_ON_START=true`, and
`instrumentation.ts` applies new migrations from `drizzle/` before the server takes requests.

## Pull token

A classic GitHub token with only the `read:packages` scope (GHCR does not accept
fine-grained tokens), with an expiration date. To create or renew it: open
<https://github.com/settings/tokens/new>, tick `read:packages`, copy the token, run
`scripts/ghcr-pull-secret.sh` (it reads the clipboard, checks the token against GHCR,
stores it encrypted and clears the clipboard), commit and push. Running pods keep working
when the token expires; only the next image pull fails (`ImagePullBackOff`).

## Checks

| Check | Command | Healthy |
| --- | --- | --- |
| Pod | `kubectl --kubeconfig ~/.kube/homehub.yaml -n amorini get pods` | `1/1 Running` |
| Logs | `kubectl --kubeconfig ~/.kube/homehub.yaml -n amorini logs deploy/amorini` | `Database migrations applied`, no errors |
| Protection | `curl -s -o /dev/null -w '%{http_code}\n' https://amorini.home.francesconicotra.com:8443` | `302` to Authelia |

## Migration from systemd (done 2026-12-05)

The old setup: `amorini.service` running `next start` from `~/amorini`, database
`~/amorini-data/amorini.db`, Caddy in front on `amorini.home.arpa`.

1. Both users have a second factor in Authelia (the app is behind it).
2. The image exists (pull request merged), `newTag` is set, the pull token is stored.
3. On the server, stop the old service and take a consistent copy of the database
   (`.backup` includes what is still in the WAL file):

   ```bash
   sudo systemctl disable --now amorini
   mkdir -p ~/amorini-import && sqlite3 ~/amorini-data/amorini.db ".backup $HOME/amorini-import/amorini.db"
   ```

4. Add `clusters/homelab/apps/amorini.yaml`, commit and push. The pod's `import-database`
   init container copies `~/amorini-import/amorini.db` into the empty volume; it refuses to
   start if there is nothing to import, so a mistake never yields an empty app.
5. Each person opens the new URL, logs in, adds it to the home screen again and turns
   notifications back on (a new address is a new app for the browser: old sessions,
   the installed icon and push permissions belong to `amorini.home.arpa`).
6. Clean up in a commit: remove the `import-database` init container and the `import`
   volume from `deployment.yaml`; then delete `~/amorini-import` on the server
   (it holds a copy of the data).

Done on 2026-12-05: database imported (integrity check ok), both users moved to the new
address, home-screen app and notifications set up again; the import step and the staged copy
are removed. The old code (`~/amorini`), database (`~/amorini-data`) and the disabled unit
stay on the server until the Phase 3 cutover.
