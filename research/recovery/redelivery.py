"""Replay the last observed wake with and without a correct host consumption flag."""
import json
from pathlib import Path
import subprocess
import sys


binary, corpus = sys.argv[1:]
traces = json.loads(Path(corpus).read_bytes())
budget = traces[0]["budget"]
cases = []
for trace in traces:
    prefix = [e for e in trace["events"] if e["kind"] in ("timeout", "wake")]
    if prefix[-1]["kind"] == "wake":
        for consumed in (True, False):
            again = dict(prefix[-1], consumed=consumed)
            cases.append(dict(budget=budget, events=prefix + [again]))

payload = json.dumps(cases, separators=(",", ":")).encode()


def restore(command):
    run = subprocess.run(command + ["restore"], input=payload, stdout=subprocess.PIPE,
                         timeout=60, check=True)
    return json.loads(run.stdout)["rows"]


rows = restore([binary])
if rows != restore(["node", "research/recovery/xstate.cjs"]):
    raise ValueError("different restored results")
extra = changed = offset = 0
for case in cases:
    events = case["events"]
    offset += len(events)
    prior, final = rows[offset - 2:offset]
    # The same wake has already been processed, even if its ledger entry was lost.
    expected = prior[:3] + [""]
    if events[-1]["consumed"]:
        if final != expected:
            raise ValueError("consumed wake changed the state or requested work")
    else:
        extra += bool(final[3])
        changed += final[:3] != expected[:3]
if not cases or offset != len(rows):
    raise ValueError("missing or excess rows")
print(json.dumps(dict(budget=budget, pairs=len(cases)//2, steps=offset,
                      consumedChanges=0, forgottenRequests=extra, forgottenChanges=changed)))
