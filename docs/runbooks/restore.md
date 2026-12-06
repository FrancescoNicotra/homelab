# Restore

How to bring the apps' data back from the backups described in [backup.md](backup.md).
The cluster itself (apps, configuration, secrets) comes from git: this runbook is only
about data.

**Tested on 2026-12-06** with `scripts/restore-drill.sh`: from an empty Ubuntu 24.04 VM on the
Mac to every app's data restored and opened by its own software in **1 minute 42 seconds**
(details at the end).

## Before you start

| You need | Where |
| --- | --- |
| The age key | `~/.config/sops/age/keys.txt` on the Mac, or its offline copy |
| restic's password | login Keychain, item `homelab-restic` (`security find-generic-password -a homelab -s homelab-restic -w`), or `sops -d --extract '["stringData"]["RESTIC_PASSWORD"]' clusters/homelab/manifests/backup/secrets.sops.yaml` |
| A copy | the server's `/srv/backups/restic` (tags `full` and `critical`), or the Mac's `~/Backups/homehub-restic` (`critical`) |
| restic on the machine that restores | `brew install restic` on the Mac, `restic` is in the server's base packages (`roles/common`) |

Pick the copy: the server's if its disk is fine (it has the photos and the newest night),
the Mac's if the server is gone. List what is there:

```bash
scripts/restic-mac.sh snapshots            # the Mac's copy
scripts/restic-mac.sh --server snapshots   # the server's
```

Paths inside a snapshot are the server's at backup time: `/data/pvc-<uid>_<namespace>_<claim>/…`
for volumes, `/staging/amorini.db` and `/staging/authelia.db` for SQLite. A rebuilt cluster
gives its volumes new uids: restore to a scratch directory, then copy into the new volume.

## 1. Check the data first

On any Ubuntu machine with Docker, or the rebuilt server, `scripts/restore-verify.sh`
restores the latest `critical` snapshot and opens each app's data with the app's own
software (CouchDB, Postgres with VectorChord, SQLite). It prints document, row and asset
counts to compare with what you expect. Use it before overwriting anything.

## 2. Put an app's data back

On the server, as `fra`. Volumes live in `/srv/k3s-data/pvc-<uid>_<namespace>_<claim>`.
In every case: stop the app, restore to `/tmp/restore`, copy into the volume with the app's
owner, start the app. Commands assume `export KUBECONFIG=~/.kube/homehub.yaml` on the Mac
for `kubectl`, and an SSH session on the server for the rest.

```bash
# On the server: restic asks for the password.
sudo restic -r /srv/backups/restic restore latest --tag full --target /tmp/restore
```

From the Mac's copy instead (server rebuilt): `scripts/restic-mac.sh restore latest --tag critical
--target ~/restore`, then `rsync -a ~/restore/ fra@192.168.1.253:/tmp/restore/`.

| App | Stop | Copy into the volume | Owner |
| --- | --- | --- | --- |
| CouchDB | `kubectl -n couchdb scale statefulset couchdb --replicas=0` | `/tmp/restore/data/*_couchdb_data-couchdb-0/` → the new `*_couchdb_data-couchdb-0/` | `5984:5984` |
| Amorini | `kubectl -n amorini scale deploy amorini --replicas=0` | `/tmp/restore/staging/amorini.db` → `*_amorini_amorini-data/amorini.db` | `1000:1000` |
| Authelia | `kubectl -n authelia scale deploy authelia --replicas=0` | `/tmp/restore/staging/authelia.db` → `*_authelia_authelia-data/db.sqlite3` | `65534:65534` |
| Immich photos | `kubectl -n immich scale deploy immich-server --replicas=0` | `/tmp/restore/data/*_immich_immich-library/` → the new `*_immich_immich-library/` (server copy only) | `1000:1000` |

```bash
# Example, CouchDB: delete what is there, copy, fix the owner.
new=$(sudo sh -c 'echo /srv/k3s-data/*_couchdb_data-couchdb-0')
sudo rsync -a --delete /tmp/restore/data/*_couchdb_data-couchdb-0/ "$new/"
sudo chown -R 5984:5984 "$new"
```

For SQLite, delete any `-wal` and `-shm` file next to the database in the volume first:
they belong to the database being replaced.

Then scale back to 1 (`--replicas=1`) and check the app (its runbook).

### Immich's database

Its data is the newest dump in the library's `backups/`, not files. With Immich's server
stopped and the database cluster running:

```bash
dump=$(sudo sh -c 'ls /tmp/restore/data/*_immich_immich-library/backups/immich-db-backup-*.sql.gz' | tail -1)
sudo gunzip -c "$dump" | kubectl -n immich exec -i immich-database-1 -c postgres -- \
  psql -v ON_ERROR_STOP=1 -U postgres -d app
kubectl -n immich scale deploy immich-server --replicas=1
```

The dump drops and recreates every object (`--clean`) and gives them to the role `app`,
which CloudNativePG creates. Immich runs its migrations at start if the dump is older.

## 3. After a restore

- `scripts/drift-check.sh` and ArgoCD: everything `Synced/Healthy`.
- Run a backup now (`kubectl -n backup create job --from=cronjob/restic-backup manual-$(date +%s)`):
  the restored state becomes the newest snapshot.
- Write what happened in `docs/postmortems/`.

## Drill log

2026-12-06, `scripts/restore-drill.sh` on the admin Mac (Apple silicon, Multipass 1.17.2),
VM with 2 CPUs and 4 GB, from the Mac's copy (2 `critical` snapshots, 30 MiB):

| Step | Time |
| --- | --- |
| Ubuntu 24.04 VM created (image downloaded) | 0:43 |
| restic (Ubuntu's 0.16), sqlite3, jq, Docker installed | 0:14 |
| Repository copied into the VM | < 0:01 |
| Restored (21 files, 30 MiB) and verified | 0:45 |
| **Total** | **1:42** |

| Data | Restored | On the server at backup time |
| --- | --- | --- |
| CouchDB `secondbrain` | 362 documents, opened by CouchDB 3.5.3 | 362 documents |
| Immich database | dump loaded into Postgres 18 + VectorChord: 86 tables, 104 migrations, 1 user, 0 assets | 1 user, 0 assets |
| Amorini | integrity ok, 120 rows | |
| Authelia | integrity ok, 73 rows | |

A second run, with the Ubuntu image already on the Mac, took 1:15 (VM in 0:22).

Ubuntu 24.04's restic (0.16) reads the repository written by restic 0.20.0. The time grows with
the data: today it is mostly the VM and the packages. Immich's photos (server copy only)
were empty and not part of the drill. Rerun the drill after large changes, and at least
every three months.
