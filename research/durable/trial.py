"""One instrumented process per trial, with a real crash boundary for recovery trials."""
from collections import Counter
import json
from pathlib import Path
import resource
import sys
from time import monotonic_ns

from host import Host, interrupt, session


def summarize(host):
    cases = list(host.r.execute("SELECT * FROM evidence ORDER BY work"))
    jobs = list(host.h.execute("SELECT work,state,outcome,observed FROM jobs ORDER BY work"))
    closed = missed = wrong = held = pending = 0
    outcomes = Counter()
    delays = []
    for (w, day, truth), (job, snapshot, result, observed) in zip(cases, jobs, strict=True):
        state = json.loads(snapshot)
        if job != w or bool(result) != (state["state"] == "done" and "operationRef" not in state):
            raise ValueError("outcome and state differ")
        known = day <= 60 and truth != "no_terminal"
        if result:
            if not known or truth != result or observed < day:
                wrong += 1
            else:
                closed += 1
                outcomes[result] += 1
                delays.append(observed - day)
        else:
            if state.get("operationRef") != "op1":
                raise ValueError("lost operation")
            missed += known
            held += not known
    pending = host.h.execute("SELECT count(*) FROM queue WHERE ack=0").fetchone()[0]
    reads = host.r.execute("SELECT count(*) FROM receipts").fetchone()[0]
    steps = host.h.execute("SELECT count(*) FROM journal").fetchone()[0]
    if pending or wrong or closed+missed+held != len(cases):
        raise ValueError("unexplained queue or closure")
    return dict(n=len(cases), closed=closed, missed=missed, wrong=wrong, held=held, pending=pending,
                reads=reads, steps=steps, labels=outcomes, delayDaysCeilPoll=sum(delays),
                maxDelayDaysCeilPoll=max(delays, default=0))


def finish(host, worker):
    for day in (30, 60):
        host.step(worker, day, "wake", f"w{day}", f"w{day}")
        host.drain()
        host.step(worker, day, "cancel", f"c{day}", f"c{day}")
        host.step(worker, day, "accepted", f"a{day}", f"a{day}")


def trial(host, stage, cut, days):
    if stage == "full":
        host.initialize(days)
        with session(host.command) as worker:
            for day, kind, ident in [(0, "timeout", "t"), (14, "wake", "w14"), (14, "wake", "alias")]:
                host.step(worker, day, kind, ident, "w14" if day else "t")
                host.drain()
            finish(host, worker)
        start = monotonic_ns()
        checked = host.check()
        audit = monotonic_ns()-start
        return dict(**summarize(host), storage=host.cost(), checked=checked, auditNs=audit)
    if stage == "cut":
        host.initialize(days)
        with session(host.command) as worker:
            host.step(worker, 0, "timeout", "t", "t")
            host.drain()
            changes, = host.plan(worker, 14, "wake", "w14", "w14")
        host.commit(changes, cut)
        if cut == "startup":
            host.close()
            host = Host(directory, engine, cli, auditor, True)
            host.check()
            interrupt(cut, "startup")
        host.drain(cut)
        raise ValueError("missed crash")
    if stage == "resume":
        host.check()
        host.drain()
        with session(host.command) as worker:
            host.step(worker, 14, "wake", "alias", "w14")
            host.drain()
            recovered = monotonic_ns()
            finish(host, worker)
        host.check()
        return dict(**summarize(host), recovered=recovered, attempts=host.sent)
    if stage == "faults":
        host.initialize(days[:1])
        with session(host.command) as worker:
            a, = host.plan(worker, 0, "timeout", "t", "t")
            b, = host.plan(worker, 0, "timeout", "alternate", "t")
        other = Host(directory, engine, cli, auditor, True)
        first, last = (a,b) if cut == "ab" else (b,a)
        host.commit(first)
        try:
            other.commit(last)
        except ValueError as exc:
            if str(exc) != "stale plan":
                raise
        else:
            raise ValueError("accepted stale version")
        other.close()
        host.check()
        for table in ("seen", "queue"):
            host.h.execute(f"DELETE FROM {table}")
            host.check("1 unavailable")
            host.h.rollback()
        host.drain()
        host.r.execute("DELETE FROM receipts")
        try:
            host.check()
        except ValueError as exc:
            if str(exc) != "missing receipt":
                raise
        else:
            raise ValueError("unverified delivery")
        host.r.rollback()
        host.check()
        return dict(staleRejected=1, missingRejected=3)
    raise ValueError("unknown stage")


stage, engine, scheme, cut, temp, path, cli, auditor = sys.argv[1:]
directory = Path(temp)
counts = json.loads(Path(path).read_bytes())["counts"]
labels = [(d, k) for d, k, n in counts if d > 14 for _ in range(n)]
if stage != "full":
    labels = labels[::210]  # 16 cases across the same duration distribution
host = Host(directory, engine, cli, auditor, scheme == "stable")
result = trial(host, stage, cut, [(i, d, k) for i, (d,k) in enumerate(labels)])
host.close()
this = resource.getrusage(resource.RUSAGE_SELF)
children = resource.getrusage(resource.RUSAGE_CHILDREN)
print(json.dumps(dict(**result, cpu=this.ru_utime+this.ru_stime+children.ru_utime+children.ru_stime,
                      hostRSS=this.ru_maxrss, maxChildRSS=children.ru_maxrss)))
