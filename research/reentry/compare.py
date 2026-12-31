"""Same synthetic decisions before/after. No real sessions, jobs or provider calls."""
import json
import os
from pathlib import Path
import subprocess
import sys

root = Path(os.environ["VERIFY_LOGS"])
tmp = Path(os.environ["TMPDIR"])
rows = []


def add(name, history="ABAB", next_step="A", verdict="stalled", *, cycle="AB",
        threshold=2, progress=None, case="ordinary", status="", sessions=(), delivery="unknown"):
    event = dict(id="fresh", kind="wake", consumed=False)
    state = dict(state="reconciling", operationRef="op", remainingSteps=2)
    if status == "duplicate":
        event.update(consumed=True)
    elif status == "cancel":
        event.update(kind="cancel")
    elif status == "late":
        state["state"] = "done"
        event.update(kind="accepted", operationRef="op")
    elif status == "empty":
        state["remainingSteps"] = 0
    elif status == "terminal":
        state["state"] = "done"
    request = dict(schema="loop/step/v1", requestId="r", scopeRef="scope", workId="job",
                   revision="v1", input=dict(snapshot=state, event=event, now="2026-12-31T01:02:03Z"))
    progress = progress or "-" * len(history)
    if len(history) != len(progress):
        raise ValueError(name)
    rows.append(dict(name=name, history=history, next=next_step, cycle=cycle, threshold=threshold,
                     ignoring="IV", progress=progress, verdict=verdict, status=status,
                     case=case, sessions=sessions, acknowledged=delivery=="acknowledged",
                     delivery=delivery, request=json.dumps(request, separators=(",", ":"))))


add("short", "AB", verdict="none")
add("threshold")
add("other", next_step="C", verdict="none")
add("complete", next_step=None, verdict="none", status="late")
add("abort", next_step=None, verdict="none", status="cancel")
add("ignored", "ABIVIABIVIVI")
add("break", "ABCAB", verdict="none")
add("progress", progress="---+", verdict="progressing")
add("ignored-progress", "ABABI", verdict="progressing", progress="----+")
add("no-proof", progress="--?-", verdict="unknown")
add("earlier-progress", "ABABAB", progress="+-----")
add("same-step", "AAA", cycle="A", threshold=3)
add("same-step-exit", "A"*11, next_step="C", cycle="A", threshold=10, verdict="none")
add("same-step-limit", "A"*10, cycle="A", threshold=10)
add("restarted-judgment", "AB", verdict="none")  # new window after host intervention
add("duplicate", status="duplicate", next_step=None, verdict="none")
add("empty", status="empty", next_step=None, verdict="none")
add("terminal", status="terminal", next_step=None, verdict="none")

# The same operation was launched before the crash. Session bindings are host evidence.
for case, evidence, expected in (
    ("live", [["d","s1"]], "running/s1"),
    ("spaced", [["d","s1"]], "running/s1"),
    ("missingPID", [], "unknown"),
    ("missingMeta", [], "unknown"),
    ("missingPrompt", [], "unknown"),
    ("recoverError", [], "unknown"),
    ("wrongOrder", [], "unknown"),
    ("otherDelivery", [["d2","s1"]], "unknown"),
    ("ambiguous", [["d","s1"],["d","s2"]], "denied"),
    ("receipt", [], "acknowledged"),
    ("cancelled", [], "unknown"),
    ("noSession", [], "unknown"),
):
    add(case, "", None, "none", case=case, sessions=evidence, delivery=expected,
        status="terminal" if case=="cancelled" else "")


def swift(binary):
    raw = subprocess.check_output([tmp/binary], input=json.dumps(rows).encode(), timeout=30)
    outputs = json.loads(raw)
    for inp, result in zip(rows, outputs, strict=True):
        if result["name"] != inp["name"]:
            raise ValueError("order")
        result["response"] = json.loads(result["response"])["output"]
    return outputs


if __name__ == "__main__":
    if sys.argv[1] == "before":
        report = swift("before")
        (root/"before.json").write_text(json.dumps(report))
        print("inputs", len(report), "unresolved requests",
              sum(r["response"]["request"]=="reconcile" for r in report))
    else:
        before = json.loads((root/"before.json").read_text())
        after = swift("after")
        for row, old, new in zip(rows, before, after, strict=True):
            if old["response"] != new["response"] or (new["cycle"],new["delivery"]) != (row["verdict"],row["delivery"]):
                raise ValueError((row,old,new))
        (root/"after.json").write_text(json.dumps(after))
        print("v1 matched",len(after),"cycles",sum(r["case"]=="ordinary" for r in rows),
              "restarts",sum(r["case"]!="ordinary" for r in rows))
