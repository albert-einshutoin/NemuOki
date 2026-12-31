"""Compare trusted JSON frames from main.swift. No live work or network adapters."""
import json
from pathlib import Path
import sys
import time

root = Path(__file__).resolve().parent
sys.path.insert(0, str(root.parents[1]))
from script.products.cli_io import decode, exchange, session

artifacts, executable = sys.argv[1:]
clock = time.perf_counter_ns
rows = []
for line in (Path(artifacts) / "frames.tsv").read_bytes().splitlines():
    raw, expected = line.split(b"\t")
    rows.append((raw + b"\n", json.loads(expected)))
if len(rows) != 10175:
    raise ValueError("wrong corpus")
warm = [row for row in rows if row[1]["workId"] in ("recovery", "order", "failure")]

# Valid JSON with a repeated member or an extra key. A normalizing parser may erase these.
first = rows[0][0]
probes = [b'{"revision":"v0",' + first[1:], b'{"extra":1,' + first[1:]]


def trial(method, complete):
    cmd = [executable] if method == "swift" else [
        "bun", "--no-env-file", "--no-install", str(root / "bridge.mjs"), artifacts, method]
    start = clock()
    with session(cmd) as child:
        reply = exchange(child, first)
        startup = clock() - start
        if decode(reply) != rows[0][1]:
            raise ValueError((method, "startup"))
        # Same warm-up for every process, including the full replay.
        for raw, expected in rows[:37]:
            if decode(exchange(child, raw)) != expected:
                raise ValueError((method, "warm-up"))
        timings = []
        for raw, expected in warm:
            start = clock()
            reply = exchange(child, raw)
            timings.append(clock() - start)
            if decode(reply) != expected:
                raise ValueError((method, "timed", expected, reply))
        result = dict(startup=startup, warm=timings)
        if complete:
            for i, (raw, expected) in enumerate(rows):
                if decode(exchange(child, raw)) != expected:
                    raise ValueError((method, i))
            result["matched"] = len(rows)
            result["malformed"] = [decode(exchange(child, p)) for p in probes]
        return result


methods = ["swift", "branch", "table", "moon", "instance", "bend"]
runs = {k: [] for k in methods}
for i in range(3):
    for k in methods[i:] + methods[:i]:
        runs[k].append(trial(k, i == 2))
for reply in runs["swift"][-1]["malformed"]:
    if reply.get("error", {}).get("code") != "invalid":
        raise ValueError("Swift accepted malformed frame")
print(json.dumps(runs))
