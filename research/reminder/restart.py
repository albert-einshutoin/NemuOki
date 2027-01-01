"""Synthetic host experiment. Each observation starts a fresh probe process."""
import json
import os
from pathlib import Path
import subprocess
import tempfile


root = Path(os.environ["TMPDIR"])
binary = root / "probes"
start = "2027-01-01T00:00:00Z"
first = "2027-01-01T00:00:10Z"
second = "2027-01-01T00:01:10Z"
checks = 0


def observe(record, now, *, consumed=False, pending=False):
    global checks
    row = dict(name="firing", reason="approval", activity=start, due=first, last=record["last"],
               attempts=record["attempts"], limit=2, quiet=60, consumed=consumed, pending=pending,
               phase="done" if record["resolved"] else "waiting", now=now)
    output = subprocess.check_output([binary], input=json.dumps([row]).encode(), timeout=10)
    checks += 1
    return json.loads(output)[0]["action"]


with tempfile.TemporaryDirectory(prefix="reminder-restart-", dir=root) as directory:
    path = Path(directory) / "ledger.json"

    def save(record):
        staging = path.with_suffix(".tmp")
        staging.write_text(json.dumps(record))
        os.replace(staging, path)

    def load():
        return json.loads(path.read_text())

    save(dict(attempts=0, last=None, seen=False, resolved=False))
    assert observe(load(), start) == "wait"
    assert observe(load(), first) == "remind"
    # Simulate a committed attempt. The test supplies consumption and operation status separately.
    save(dict(attempts=1, last=first, seen=True, resolved=False))
    assert observe(load(), first, consumed=True) == "none"
    for _ in range(32):
        record = load()
        assert record["seen"] and not record["resolved"]
        assert observe(record, "2027-01-01T00:01:00Z") == "wait"
    assert observe(load(), second) == "remind"
    assert observe(load(), second, pending=True) == "reconcile"
    save(dict(attempts=2, last=second, seen=True, resolved=False))
    assert observe(load(), "2028-01-01T00:00:00Z") == "stopped"
    record = load()
    record["resolved"] = True
    save(record)
    assert observe(load(), "2028-01-01T00:00:00Z") == "stopped"
    print(json.dumps(dict(probe_processes=checks, failures=0, synthetic_host=True)))
