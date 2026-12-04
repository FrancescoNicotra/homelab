# CouchDB

Sync server for Obsidian Self-hosted LiveSync (database `secondbrain`).
URL for LiveSync: `https://couchdb.home.francesconicotra.com:8443` (port 8443 until Phase 3's cutover).

| What | Where |
| --- | --- |
| Manifests | `clusters/homelab/manifests/couchdb` (StatefulSet on the official `couchdb` image) |
| Settings (CORS for Obsidian, sizes, login required) | `clusters/homelab/manifests/couchdb/files/homehub.ini` |
| Admin user and password, cookie secret, Erlang cookie | `clusters/homelab/manifests/couchdb/secrets.sops.yaml`, filled by `scripts/couchdb-secrets.sh` |
| Data | PVC `couchdb/data-couchdb-0`, under `/srv/k3s-data` on the host |

No Authelia in front: LiveSync logs in with HTTP basic auth and cannot follow a login
page. CouchDB itself requires a login for every request and its databases are admin-only;
a NetworkPolicy lets only Traefik reach the pod; and, like every app, it is reachable only
from the LAN and the VPN. LiveSync also encrypts the notes end to end before they reach
the server.

## Checks

| Check | Command | Healthy |
| --- | --- | --- |
| Pod | `kubectl --kubeconfig ~/.kube/homehub.yaml -n couchdb get pods` | `1/1 Running` |
| Login required | `curl -s -o /dev/null -w '%{http_code}\n' https://couchdb.home.francesconicotra.com:8443/_all_dbs` | `401` |

## Migration from Docker (done 2026-12-04)

The old CouchDB 3.4 ran in Docker (`~/couchdb`, port 5984 on the LAN). Data moves with
CouchDB's own replication, not by copying files, so the new server (3.5) writes its own
files. The admin user and password are the old ones (imported by `scripts/couchdb-secrets.sh`),
so LiveSync only needs the new URL.

1. ArgoCD deploys the new, empty CouchDB.
2. Replicate `secondbrain` from the old server into the new one, through a port-forward
   from the admin machine (credentials stay in shell variables, never printed):

   ```bash
   export KUBECONFIG=~/.kube/homehub.yaml
   kubectl -n couchdb port-forward couchdb-0 15984:5984 >/dev/null &
   f=clusters/homelab/manifests/couchdb/secrets.sops.yaml
   u=$(sops -d --extract '["stringData"]["COUCHDB_USER"]' $f)
   p=$(sops -d --extract '["stringData"]["COUCHDB_PASSWORD"]' $f)
   jq -n --arg u "$u" --arg p "$p" '{
       source: {url: "http://192.168.1.253:5984/secondbrain", auth: {basic: {username: $u, password: $p}}},
       target: {url: "http://127.0.0.1:5984/secondbrain",     auth: {basic: {username: $u, password: $p}}},
       create_target: true}' \
     | curl -s -K <(printf 'user = "%s:%s"\n' "$u" "$p") -H 'Content-Type: application/json' \
         -X POST http://127.0.0.1:15984/_replicate -d @- | jq '{ok, docs_written, doc_write_failures}'
   ```

   Replication skips `_local` documents, and LiveSync keeps two of them on the server:
   `_local/obsidian_livesync_sync_parameters` (the PBKDF2 salt of the end-to-end encryption)
   and `_local/obsydian_livesync_milestone` (accepted devices, lock state). Copy both
   **before** any device connects: a device that finds no salt writes a new one, and the
   notes encrypted with the old salt no longer decrypt. For each of the two:

   ```bash
   d=/secondbrain/_local/obsidian_livesync_sync_parameters   # then obsydian_livesync_milestone
   rev=$(curl -s -K <(printf 'user = "%s:%s"\n' "$u" "$p") "http://127.0.0.1:15984$d" | jq -r '._rev // empty')
   curl -s -K <(printf 'user = "%s:%s"\n' "$u" "$p") "http://192.168.1.253:5984$d" \
     | jq --arg rev "$rev" 'if $rev == "" then del(._rev) else ._rev = $rev end' \
     | curl -s -K <(printf 'user = "%s:%s"\n' "$u" "$p") -H 'Content-Type: application/json' \
         -X PUT "http://127.0.0.1:15984$d" -d @-
   ```

3. Compare `doc_count` on both servers (`GET /secondbrain`), and the `_all_docs` ids and revisions.
4. Point LiveSync on every device to the new URL (same user, password and database).
5. Run step 2 again to catch notes written in between, stop the old container
   (`sudo docker update --restart=no couchdb && sudo docker stop couchdb`), and point
   `~/couchdb/backup.sh` at the new URL until Phase 5 replaces it with restic.

Done on 2026-12-04: 359 documents, ids and revisions identical; every device switched;
the old container is stopped (data still in `~/couchdb/data` until the Phase 3 cutover);
port 5984 is closed; `backup.sh` reads from the new URL (previous version in
`backup.sh.pre-k3s`) and its first run copied 362 documents to R2.

## Change the password

Set `COUCHDB_PASSWORD` back to `REPLACE_ME` with `sops set`, put the new password in with
`sops set --value-stdin`, commit and push, then update LiveSync on every device.
The admin entry lives in `etc/local.d/docker.ini` inside the pod, rewritten at every start
from the Secret.
