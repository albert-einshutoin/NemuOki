"""Validate the paired logs against day counts, then report resource and recovery costs."""
from collections import Counter
import json
from math import ceil
from pathlib import Path
from statistics import median
import sys

root = Path(sys.argv[1])
days = json.loads((root/"days.json").read_text())
cohort = [(d,k) for d,k,n in days["counts"] if d>14 for _ in range(n)]
out = dict(source=days)


def rows(name, count):
    values = [json.loads(line) for line in (root/(name+".jsonl")).read_text().splitlines()]
    if len(values) != count:
        raise ValueError("incomplete " + name)
    out[name] = values
    return values


def expected(tasks, baseline):
    cutoff = 30 if baseline else 60
    labels = Counter(k for d,k in tasks if k != "no_terminal" and d <= cutoff)
    closed = sum(labels.values())
    held = sum(day>60 or kind=="no_terminal" for day,kind in tasks)
    later = sum(day>30 or kind=="no_terminal" for day,kind in tasks)
    reads = len(tasks)*4 if baseline else len(tasks)*3+later
    return dict(labels=dict(labels), closed=closed, missed=len(tasks)-held-closed, held=held,
                reads=reads, wrong=0, pending=0, n=len(tasks))


def require(row, fields):
    if any(row[k] != v for k,v in fields.items()):
        raise ValueError((row,fields))


full = rows("full",12)
recoveries = rows("resume",40)
faults = rows("faults",4)
summary = {}
for engine in ["swift", "xstate"]:
    for policy in ["transport","stable"]:
        samples = [r for r in full if r["engine"]==engine and r["policy"]==policy]
        if len(samples) != 3:
            raise ValueError("missing pair")
        target = expected(cohort, policy=="transport")
        for r in samples:
            require(r, dict(target, checked=3330))
        wall = [r["wallNs"]/1e6 for r in samples]
        n = target["closed"]
        summary[engine+"-"+policy] = dict(wallMs=[min(wall),median(wall),max(wall)],
            auditMs=median(r["auditNs"] for r in samples)/1e6,
            wallMsPerClosed=median(wall)/n, cpuMsPerClosed=median(r["cpu"] for r in samples)*1000/n,
            hostMiB=max(r["hostRSS"] for r in samples)/2**20, childMiB=max(r["maxChildRSS"] for r in samples)/2**20,
            dbBytesPerClosed=median(sum(r["storage"].values()) for r in samples)/n, readsPerClosed=target["reads"]/n)
    samples = [r for r in recoveries if r["engine"]==engine]
    times = sorted(r["recoveryNs"]/1e6 for r in samples)
    row = dict(median=median(times), p95=times[ceil(.95*len(times))-1], p99=times[ceil(.99*len(times))-1])
    for cut in ["transaction","committed","received","startup"]:
        group = [r for r in samples if r["cut"]==cut]
        if len(group)!=5:
            raise ValueError("missing cut")
        for r in group:
            require(r, expected(cohort[::210],False))
        row[cut] = median(r["recoveryNs"] for r in group)/1e6
    summary[engine+"-recoveryMs"] = row
    for cut in ["ab","ba"]:
        r, = [r for r in faults if r["engine"]==engine and r["cut"]==cut]
        require(r, dict(staleRejected=1, missingRejected=3))
out["summary"] = summary
print(json.dumps(out, indent=2))
