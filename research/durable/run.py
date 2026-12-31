"""Repeat in alternating order, one process at a time. No network access is used."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

group, days, cli, audit, legacy = sys.argv[1:]
script = str(Path(__file__).with_name("trial.py"))
engines = ["swift", "xstate"]


def launch(directory, stage, engine, policy, cut):
    start = time.monotonic_ns()
    run = subprocess.run([sys.executable, "-B", script, stage, engine, policy, cut, directory, days,
                          cli, audit if policy == "stable" else legacy],
                         stdout=subprocess.PIPE, timeout=120)
    elapsed = time.monotonic_ns()-start
    if stage == "cut":
        if run.returncode != 73:
            raise ValueError(("no confirmed interruption", run.returncode))
        return
    run.check_returncode()
    result = json.loads(run.stdout)
    if stage == "resume":
        result["recoveryNs"] = result.pop("recovered")-start
    return dict(**result, wallNs=elapsed, engine=engine, policy=policy, cut=cut)


def compare(policy, cut, iteration):
    results = []
    for engine in (engines if iteration % 2 == 0 else reversed(engines)):
        with tempfile.TemporaryDirectory(dir=os.environ["TMPDIR"]) as directory:
            if group == "resume":
                launch(directory, "cut", engine, policy, cut)
            out = launch(directory, group, engine, policy, cut)
        print(json.dumps(out), flush=True)
        results.append({k: v for k, v in out.items() if k not in
                        ("engine", "cpu", "hostRSS", "maxChildRSS", "storage", "recoveryNs", "wallNs", "auditNs")})
    if results[0] != results[1]:
        raise ValueError("paired results differ")
    return results[0]


if group == "full":
    for i in range(3):
        for policy in (["stable", "transport"] if i == 1 else ["transport", "stable"]):
            result = compare(policy, "-", i)
            if result["n"] != 3330 or result["checked"] != 3330 or result["wrong"] or result["held"] != 291:
                raise ValueError("cohort changed")
            if result["missed"] != (0 if policy == "stable" else 1314):
                raise ValueError("unexpected missed cases")
elif group == "resume":
    reference = None
    for i in range(5):
        for cut in ("transaction", "committed", "received", "startup"):
            result = compare("stable", cut, i)
            metrics = (result["closed"],result["held"],result["reads"])
            if result["n"] != 16 or result["missed"] or (reference and metrics != reference):
                raise ValueError("recovery diverged")
            reference = metrics
elif group == "faults":
    for i, order in enumerate(("ab", "ba")):
        compare("stable", order, i)
else:
    raise ValueError("select full, resume or faults")
