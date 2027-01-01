"""Independent synthetic snapshots. Only the fixed function comparison reads public source."""
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import subprocess
import sys
from statistics import median

logs = Path(os.environ["VERIFY_LOGS"])
tmp = Path(os.environ["TMPDIR"])
rows = []
expected = {}


def at(day):
    if day is None:
        return None
    t = datetime(2027, 1, 1, tzinfo=timezone.utc) + timedelta(days=day)
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


def add(name, now, want, *, activity=0, due=None, last=None, count=0, limit=2,
        reason="decision", pending=False, consumed=False, phase="waiting"):
    rows.append(dict(name=name, now=at(now), reason=reason, activity=at(activity), due=at(due),
                     attempts=count, limit=limit, last=at(last), quiet=(7 if count else 3) * 86400,
                     consumed=consumed, pending=pending, phase=phase))
    expected[name] = want


add("young", 2, "wait")
add("first", 3, "remind")
add("seen-unresolved", 4, "remind", reason="approval")
add("short-deadline", 1, "remind", due=1)
add("too-soon", 4, "wait", last=3, count=1, due=1)
add("second", 10, "remind", last=3, count=1)
add("second-late", 10, "wait", last=6, count=1)
add("capped", 45, "stopped", last=10, count=2, due=1)
add("bot-reply", 16, "stopped", last=10, count=2, due=1)
rows[-1]["message"] = at(13)  # Thread activity, with no verified progress.
add("progress", 6, "wait", activity=4, last=3, count=1)
add("same-second", 6, "wait", activity=3, last=3, count=1)
add("resumed", 11, "remind", activity=4, last=3, count=1)
add("new-episode", 16, "remind", activity=13)
add("off", 3, "stopped", limit=0, due=1)
add("evidence", 3, "stopped", reason="external", due=1)
add("expired", 3, "reevaluate", reason="invalidated", due=1)
add("duplicate", 3, "none", consumed=True, due=1)
add("unknown-effect", 3, "reconcile", pending=True, due=1)
add("paused", 4, "stopped", phase="paused", due=1)
add("closed", 4, "stopped", phase="done", due=1)


def fraction(n, total):
    return {"n": n, "total": total, "rate": n / total if total else None}


def decision_replay():
    # Host-only counterfactual. One prior title match per lookup on day 3.
    # status, same scope/version, validity end (exclusive), needs fresh approval, reference answer
    cases = [
        ("reviewed", True, 4, False, True), ("reviewed", True, 6, False, True),
        ("reviewed", True, 8, False, True), ("reviewed", True, 3, False, False),
        ("reviewed", False, 4, False, False), ("reviewed", True, 4, True, False),
        ("superseded", True, 4, False, False), ("read", True, 4, False, False),
        ("reviewed", True, None, False, None),
    ]
    output = {}
    for mode in ["ask", "title", "checked"]:
        used = repeated = wrong = unknown = 0
        for status, same, end, approval, valid in cases:
            if mode == "ask":
                repeated += valid is True
                continue
            if mode == "checked" and not (
                status == "reviewed" and same and end is not None and end > 3 and not approval
            ):
                continue  # Reassess, never infer authorization.
            used += 1
            unknown += valid is None
            wrong += valid is False
        output[mode] = dict(
            reasked=fraction(repeated, sum(row[-1] is True for row in cases)),
            reused=fraction(used, len(cases)), wrong=fraction(wrong, used - unknown),
            unscored_reuses=unknown, unresolved=len(cases) - used if mode == "checked" else None)
    return output


def simulated_interventions(actual):
    # Synthetic work intervals in seconds. No interval is inferred from a read or reminder.
    intervals = {"first": (10, 30), "seen-unresolved": (20, None), "short-deadline": (60, 95),
                 "second": (5, 60), "resumed": (None, None), "new-episode": (8, 88)}
    samples = [intervals[r["name"]] for r in actual if r["action"] == "remind"]
    durations = [b - a for a, b in samples if None not in (a, b)]
    return dict(seconds=durations, median=median(durations) if durations else None,
                missing=len(samples) - len(durations))


if __name__ == "__main__":
    payload = json.dumps(rows).encode()
    actual = json.loads(subprocess.check_output([tmp / "probes"], input=payload, timeout=20))
    assert {r["name"]: r["action"] for r in actual} == expected and len(rows) == len(actual)
    def score(predicted):
        prior = [r["name"] for r in actual if expected[r["name"]] == "remind"]
        extra = [name for name, flag in predicted.items() if flag and name not in prior]
        missed = [name for name in prior if not predicted[name]]
        return dict(extra=extra, missed=missed)

    report = dict(rows=len(rows), synthetic_host=decision_replay(),
                  synthetic_interventions=simulated_interventions(actual),
                  observe_as_prompt=score({r["name"]: r["v1"] == "observe" for r in actual}),
                  reminder=score({r["name"]: r["action"] == "remind" for r in actual}))
    if sys.argv[1:] == ["--cookout"]:
        from cookout import compare
        fixed = compare(rows)
        report["cookout"] = score(dict(zip(expected, fixed.pop("nudges"), strict=True)))
        report["queue"] = fixed
    elif sys.argv[1:]:
        raise SystemExit("expected only --cookout or no options")
    print(json.dumps(report, indent=2))
    (logs / "observed.json").write_text(json.dumps(actual, indent=2))
