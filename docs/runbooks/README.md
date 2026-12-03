# Runbooks

Every alert carries a `runbook_url` annotation that points to a file in this folder.
An alert without an action to take gets deleted, not ignored.

Each runbook follows the same shape:

1. **What the alert means**: one sentence.
2. **Impact**: who notices and how badly.
3. **Diagnose**: commands to run, dashboards to open.
4. **Mitigate**: the fastest way to stop the bleeding.
5. **Fix**: the durable fix, and the issue to open.
