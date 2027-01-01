"""SQLite fault injection with E11's Swift host, synthetic read receipts only."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
from collections import Counter

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "durable"))
from host import Host, session

BATCH = 125
CUTS = ("transaction", "committed", "received", "startup")


def crash(path, cli, auditor, cut):
    host = Host(path, "swift", cli, auditor, True)
    if cut == "startup":
        host.check()
        os._exit(73)
    with session(host.command) as worker:
        changes, = host.plan(worker, 14, "wake", "w", "day14")
    host.commit(changes, cut)
    host.drain(cut)
    raise ValueError("cut not reached")


def acknowledge_saved(host):
    # This receiver is authoritative for a read. Reconcile before any redelivery.
    pending = host.h.execute("SELECT work,delivery,day FROM queue WHERE ack=0").fetchall()
    confirmed = 0
    with host.h:
        for work, delivery, day in pending:
            proof = host.r.execute("SELECT day,label FROM receipts WHERE work=? AND delivery=?",
                                   (work, delivery)).fetchone()
            if proof is None:
                continue
            if proof != (day, None):
                raise ValueError("unexpected receiver state at day 14")
            confirmed += 1
            host.h.execute("UPDATE queue SET ack=1 WHERE work=? AND delivery=?", (work, delivery))
    return confirmed


def replay(path, cli, auditor, entries, cut):
    host = Host(path, "swift", cli, auditor, True)
    host.initialize(entries)
    with session(host.command) as worker:
        host.step(worker, 0, "timeout", "t", "lost")
    host.drain()
    before = host.sent
    confirmations = 0
    if cut:
        host.close()
        stopped = subprocess.run([sys.executable, "-B", __file__, cli, auditor, str(path), cut], timeout=60)
        if stopped.returncode != 73:
            raise ValueError(("wrong exit", stopped.returncode))
        host = Host(path, "swift", cli, auditor, True)
        host.check()
        queued = host.h.execute("SELECT count(*) FROM queue WHERE ack=0").fetchone()[0]
        expected = BATCH if cut in ("received", "committed") else 0
        if queued != expected:
            raise ValueError("partial commit")
        confirmations = acknowledge_saved(host)
        if confirmations != (BATCH if cut == "received" else 0):
            raise ValueError("missing or unexpected receipt")
        # In this fixture the only crash after physical delivery is after durable receipt.
        before += confirmations
        host.drain()
    with session(host.command) as worker:
        if cut not in ("received", "committed"):
            host.step(worker, 14, "wake", "w", "day14")
            host.drain()
        host.step(worker, 14, "wake", "alias", "day14")
        host.step(worker, 30, "wake", "later", "day30")
        host.drain()
        host.step(worker, 30, "cancel", "stop", "cancel")
        host.step(worker, 30, "accepted", "ok", "late")
    host.check()
    sent = host.sent + (before if cut else 0)
    # Compare the entire logical journal and each final state, not just total counts.
    rows = list(host.h.execute("SELECT work,state,rev,outcome FROM jobs ORDER BY work"))
    journal = [(w, rev, cause, json.loads(q), json.loads(a)) for w, rev, cause, q, a in host.h.execute(
        "SELECT work,rev,cause,req,reply FROM journal ORDER BY work,rev")]
    queue = list(host.h.execute("SELECT work,delivery,ack FROM queue ORDER BY work,delivery"))
    receipts = list(host.r.execute("SELECT * FROM receipts ORDER BY work,delivery"))
    host.close()
    held = 0
    for (key, state, rev, result), (work, _, expected) in zip(rows, entries, strict=True):
        unresolved = expected == "no_terminal"
        held += unresolved
        final = dict(state="reconciling" if unresolved else "done", remainingSteps=1)
        if unresolved:
            final["operationRef"] = "op1"
        if (key, json.loads(state), result) != (work, final, None if unresolved else expected):
            raise ValueError("wrong outcome")
    if len(queue) != BATCH * 3 or any(not ack for _, _, ack in queue) or len(receipts) != sent or sent != BATCH * 3:
        raise ValueError("missing or repeated read")
    return (rows, journal, queue, receipts), Counter(pairs=BATCH, requests=sent, receipts=len(receipts),
                                                    held=held, stages=len(journal), recovered=confirmations)


def compare(cli, auditor, batches):
    if not 1 <= batches <= 80:
        raise ValueError("use 1 to 80 batches")
    counts = Counter()
    for i in range(batches):
        cut = CUTS[i % len(CUTS)]
        entries = [(w, 30, ("accepted", "cancelled", "no_terminal", "accepted")[w % 4])
                   for w in range(i * BATCH, (i + 1) * BATCH)]
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as root:
            path = Path(root)
            (path/"normal").mkdir()
            (path/"fault").mkdir()
            normal, baseline = replay(path/"normal", cli, auditor, entries, None)
            fault, measured = replay(path/"fault", cli, auditor, entries, cut)
            if normal != fault or baseline["requests"] != measured["requests"]:
                raise ValueError(("divergence", i, cut))
            counts.update(measured)
            counts[cut] += 1
    print(json.dumps(counts))


if __name__ == "__main__":
    if len(sys.argv) == 5:
        crash(Path(sys.argv[3]), sys.argv[1], sys.argv[2], sys.argv[4])
    else:
        compare(sys.argv[1], sys.argv[2], int(sys.argv[3]))
