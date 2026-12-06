"""Copy the SQLite databases to /staging with SQLite's online backup API.

Copying the file of a database that is being written can capture half a
transaction; the backup API takes a consistent copy while the app keeps running.
Runs before restic, in the CronJob's init container. Paths are local-path's
directories under /srv/k3s-data: pvc-<uid>_<namespace>_<claim>.
"""

import glob
import sqlite3
import sys

DATABASES = {
    "amorini.db": "/data/*_amorini_amorini-data/amorini.db",
    "authelia.db": "/data/*_authelia_authelia-data/db.sqlite3",
}

failed = False
for name, pattern in DATABASES.items():
    matches = glob.glob(pattern)
    if len(matches) != 1:
        print(f"ERROR: {name}: expected one file for {pattern}, found {matches}", file=sys.stderr)
        failed = True
        continue
    # Read-only: the snapshot must never write to the app's volume.
    source = sqlite3.connect(f"file:{matches[0]}?mode=ro", uri=True)
    target = sqlite3.connect(f"/staging/{name}")
    with target:
        source.backup(target)
    check = target.execute("PRAGMA integrity_check").fetchone()[0]
    source.close()
    target.close()
    if check != "ok":
        print(f"ERROR: {name}: integrity check of the copy says {check}", file=sys.stderr)
        failed = True
        continue
    print(f"{name}: copied from {matches[0]}")

sys.exit(1 if failed else 0)
