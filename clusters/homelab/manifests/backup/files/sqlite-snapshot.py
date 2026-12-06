"""Copy the SQLite databases to /staging, consistent while the apps keep running.

The volumes are mounted read-only, so SQLite cannot open them in place: a database
in WAL mode (Amorini) needs to create its -shm file even to read. Instead, the
files (database, and its -wal if any) are copied while nothing writes them:
size and modification time are the same before and after the copy, and no
rollback journal (a write in progress) exists; otherwise wait and try again.
The copy is then opened in /staging, where SQLite folds the WAL in, checked
with PRAGMA integrity_check, and written out as one self-contained file.
Runs before restic, in the CronJob's init container. Paths are local-path's
directories under /srv/k3s-data: pvc-<uid>_<namespace>_<claim>.
"""

import glob
import os
import shutil
import sqlite3
import sys
import time

DATABASES = {
    "amorini.db": "/data/*_amorini_amorini-data/amorini.db",
    "authelia.db": "/data/*_authelia_authelia-data/db.sqlite3",
}
ATTEMPTS = 30


def state(path):
    """Size and modification time of the database and its side files."""
    result = []
    for suffix in ("", "-wal", "-journal"):
        try:
            info = os.stat(path + suffix)
            result.append((suffix, info.st_size, info.st_mtime_ns))
        except FileNotFoundError:
            result.append((suffix, None, None))
    return result


def quiet_copy(source, target):
    """Copy the database and its WAL while no one writes them."""
    for _ in range(ATTEMPTS):
        before = state(source)
        if before[2][1] is not None:  # rollback journal: a write is in progress
            time.sleep(1)
            continue
        shutil.copyfile(source, target)
        if before[1][1] is not None:
            shutil.copyfile(source + "-wal", target + "-wal")
        if state(source) == before:
            return True
        for path in (target, target + "-wal"):
            if os.path.exists(path):
                os.remove(path)
        time.sleep(1)
    return False


failed = False
for name, pattern in DATABASES.items():
    matches = glob.glob(pattern)
    if len(matches) != 1:
        print(f"ERROR: {name}: expected one file for {pattern}, found {matches}", file=sys.stderr)
        failed = True
        continue
    raw = f"/tmp/{name}"
    if not quiet_copy(matches[0], raw):
        print(f"ERROR: {name}: still being written after {ATTEMPTS} attempts", file=sys.stderr)
        failed = True
        continue
    copy = sqlite3.connect(raw)
    check = copy.execute("PRAGMA integrity_check").fetchone()[0]
    if check != "ok":
        print(f"ERROR: {name}: integrity check of the copy says {check}", file=sys.stderr)
        failed = True
    else:
        target = sqlite3.connect(f"/staging/{name}")
        with target:
            copy.backup(target)
        target.close()
        print(f"{name}: copied from {matches[0]}, integrity ok")
    copy.close()

sys.exit(1 if failed else 0)
