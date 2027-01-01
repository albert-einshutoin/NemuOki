"""Time SQLite selection through durable outbox commit with the actual release CLI."""
from contextlib import closing
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import resource
import sqlite3
import subprocess
import sys
import tempfile
from time import monotonic_ns
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "durable"))
from host import db, decode, encode, responses, session

QUERY = "SELECT work,due FROM jobs WHERE due<=? ORDER BY due,work LIMIT 100"
DUE = [f"2026-11-01T06:30:{sec:02d}Z" for sec in range(8)]


def frames(worker, rows, now, *, revisions=None):
    inputs = []
    for work, due in rows:
        body = dict(snapshot=dict(state="waiting", remainingSteps=1, wakeAt=due), now=now,
                    event=dict(kind="wake", consumed=False, id=work))
        inputs.append(dict(schema="loop/step/v1", requestId=work, scopeRef="s", workId=work,
                           revision="v" if revisions is None else str(revisions[work]), input=body))
    raw = "".join(encode(r)+"\n" for r in inputs).encode()
    replies = responses(worker, raw, len(rows))
    output = []
    for (work, due), line, request in zip(rows, replies, inputs, strict=True):
        result = dict(state=dict(state="ready", remainingSteps=0), request="observe", reason="wake",
                      requestId=work+"/observe")
        if now < due:
            result = dict(state=dict(state="waiting", wakeAt=due, remainingSteps=1), request="none", reason="early")
        if decode(line) != dict(schema="loop/step/v1", requestId=work, scopeRef="s", workId=work,
                                expectedRevision=request["revision"], output=result):
            raise ValueError("wrong transition")
        output.append(result)
    return output


def clock(cli):
    zone = ZoneInfo("America/New_York")

    def candidates(local):
        instants = set()
        for fold in (0, 1):
            utc = local.replace(tzinfo=zone, fold=fold).astimezone(timezone.utc)
            if utc.astimezone(zone).replace(tzinfo=None) == local:
                instants.add(utc.strftime("%Y-%m-%dT%H:%M:%SZ"))
        return sorted(instants)

    gap = candidates(datetime(2026, 3, 8, 2, 30))
    fold = candidates(datetime(2026, 11, 1, 1, 30))
    if gap or fold != ["2026-11-01T05:30:00Z", DUE[0]]:
        raise ValueError("unexpected zone rules")
    with session([cli]) as worker:
        reasons = [frames(worker, [("w", fold[1])], instant)[0]["reason"]
                   for instant in (fold[0], fold[1], fold[0], fold[1])]
    # Reusing an old snapshot permits another wake. The host must claim a firing once.
    if reasons != ["early", "wake"] * 2:
        raise ValueError(reasons)
    return dict(gap=gap, fold=fold, staleSnapshot=reasons)


def offline(path, cli):
    # A restart may encounter the same deadline after an intervening edit.
    with closing(db(path)) as conn, conn:
        conn.executescript("""
            CREATE TABLE jobs(work TEXT PRIMARY KEY, due TEXT, rev INTEGER, consumed INTEGER DEFAULT 0);
            CREATE INDEX deadlines ON jobs(due,work);
            CREATE TABLE pending(work TEXT PRIMARY KEY, delivery TEXT UNIQUE);
        """)
        conn.executemany("INSERT INTO jobs(work,due,rev) VALUES(?,?,1)",
                         ((f"w{i:06}", DUE[0]) for i in reversed(range(1000))))
        first, = conn.execute("SELECT due FROM jobs ORDER BY due,work LIMIT 1").fetchone()
        # Advance 30 virtual minutes without arriving at the only armed timer.
        due = datetime.fromisoformat(first.replace("Z", "+00:00")).timestamp()
        ticks = sum(t >= due for t in range(int(due)-3600, int(due)-1800))
        if ticks:
            raise ValueError("unexpected firing")
    now = "2027-01-01T00:00:00Z"
    start = monotonic_ns()
    with closing(db(path)) as conn, closing(db(path)) as other, session([cli]) as worker:
        stale = conn.execute(QUERY, (now,)).fetchone()
        with other:
            other.execute("UPDATE jobs SET due=NULL,rev=2 WHERE work=?", (stale[0],))
            other.execute("UPDATE jobs SET due=?,rev=3 WHERE work=?", (stale[1], stale[0]))
        without_rev = conn.execute("SELECT count(*) FROM jobs WHERE work=? AND due=?", stale).fetchone()[0]
        with conn:
            lost = conn.execute("UPDATE jobs SET due=NULL WHERE work=? AND due=? AND rev=1", stale).rowcount
        if (without_rev, lost) != (1, 0):
            raise ValueError("stale writer")
        finished = []
        while len(finished) < 1000:
            page = conn.execute("SELECT work,due,rev FROM jobs WHERE due<=? ORDER BY due,work LIMIT 25",
                                (now,)).fetchall()
            if not page:
                raise ValueError("lost backlog")
            answers = frames(worker, [(w, d) for w, d, _ in page], now,
                             revisions={w: rev for w, _, rev in page})
            with conn:
                for (work, deadline, rev), output in zip(page, answers, strict=True):
                    if conn.execute("UPDATE jobs SET due=NULL,consumed=1,rev=rev+1 WHERE work=? AND due=? AND rev=?",
                                    (work, deadline, rev)).rowcount != 1:
                        raise ValueError("stale commit")
                    conn.execute("INSERT INTO pending VALUES(?,?)", (work, output["requestId"]))
            if not finished:
                first_ms = (monotonic_ns()-start)/1e6
            finished.extend(w for w, _, _ in page)
        duration = (monotonic_ns()-start)/1e6
        if finished != [f"w{i:06}" for i in range(1000)] or conn.execute(QUERY, (now,)).fetchone():
            raise ValueError("starvation or duplicate")
    return dict(firstMs=first_ms, drainMs=duration, pending=len(finished), staleMatched=without_rev,
                staleCommitted=lost, virtualFirings=ticks)


def trial(path, cli, size, indexed, batch):
    with closing(db(path)) as conn, conn:
        conn.executescript("""
            CREATE TABLE jobs(work TEXT PRIMARY KEY, due TEXT, consumed INTEGER DEFAULT 0, state TEXT);
            CREATE TABLE pending(work TEXT PRIMARY KEY, delivery TEXT UNIQUE);
        """)
        if indexed:
            conn.execute("CREATE INDEX deadlines ON jobs(due,work)")
        conn.executemany("INSERT INTO jobs(work,due) VALUES(?,?)",
                         ((f"w{i:06}", DUE[min(i//100,7)]) for i in reversed(range(size))))
    latencies, lookup = [], []
    # First burst includes reopening the database and starting a separate CLI process.
    start = monotonic_ns()
    with closing(db(path)) as conn, session([cli]) as worker:
        for i, now in enumerate(DUE[:7]):
            if i:
                start = monotonic_ns()
            q = monotonic_ns()
            rows = conn.execute(QUERY, (now,)).fetchall()
            lookup.append(monotonic_ns() - q)
            if rows != [(f"w{w:06}", now) for w in range(i*100, (i+1)*100)]:
                raise ValueError("missing, duplicate or out-of-order wake")
            results = frames(worker, rows, now)
            for j in range(0, len(rows), batch):
                with conn:
                    for (work, due), out in zip(rows[j:j+batch], results[j:j+batch], strict=True):
                        if conn.execute("UPDATE jobs SET due=NULL,consumed=1,state=? WHERE work=? AND due=? AND consumed=0",
                                        (encode(out["state"]),work,due)).rowcount != 1:
                            raise ValueError("stale selection")
                        conn.execute("INSERT INTO pending VALUES(?,?)", (work, out["requestId"]))
                latencies.extend([monotonic_ns()-start]*len(rows[j:j+batch]))
            if conn.execute(QUERY, (now,)).fetchone():
                raise ValueError("due item left behind")
        plan = list(conn.execute("EXPLAIN QUERY PLAN "+QUERY, (DUE[-1],)))
        if conn.execute("SELECT count(*) FROM pending JOIN jobs USING(work) WHERE consumed=1").fetchone()[0] != 700:
            raise ValueError("outbox mismatch")
        if conn.execute("PRAGMA wal_checkpoint(TRUNCATE)").fetchone()[0]:
            raise ValueError("busy")
    warm = sorted(latencies[100:])
    return dict(size=size, indexed=indexed, batch=batch, firstMs=latencies[0]/1e6,
                p95Ms=warm[569]/1e6, maxMs=warm[-1]/1e6, queryNs=lookup,
                fileBytes=path.stat().st_size, hostRSS=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
                childRSS=resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss, plan=plan)


if __name__ == "__main__":
    cli = sys.argv[1]
    if len(sys.argv) == 2:
        print(json.dumps(dict(clock=clock(cli), sqlite=sqlite3.sqlite_version)), flush=True)
        for size in (10000, 100000):
            for batch, indexed in [(1,0), (1,1), (25,1), (25,0)]:
                subprocess.run([sys.executable, "-B", __file__, cli, str(size), str(indexed), str(batch)],
                               check=True, timeout=120)
    elif sys.argv[2:] == ["offline"]:
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as root:
            print(json.dumps(offline(Path(root)/"backlog.db", cli)))
    else:
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as root:
            print(json.dumps(trial(Path(root)/"wait.db", cli, int(sys.argv[2]), bool(int(sys.argv[3])),
                                   int(sys.argv[4]))))
