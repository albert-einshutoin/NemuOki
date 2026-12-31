"""Read one public Borg task-events shard on stdin. Emit counts, never identifiers."""
from collections import Counter, defaultdict
import gzip
import hashlib
import json
import sys

raw = sys.stdin.buffer.read(1_200_001)
if hashlib.sha256(raw).hexdigest() != 'c122f250cf1f9817dc722a5b7457eb5caf122619accfada078de66d40f311501':
    raise ValueError("unexpected task_events/part-00001-of-00500.csv.gz")
groups = defaultdict(list)
for row in gzip.decompress(raw).splitlines():
    time, missing, job, index, _, kind, _ = row.split(b',', 6)
    if missing:
        raise ValueError("incomplete event")
    groups[job, index].append((int(time), int(kind)))

counts = Counter()
interruptions = Counter()
ties = repeated = 0
for history in groups.values():
    # Stable time ordering retains the source order at equal timestamps.
    history.sort(key=lambda e: e[0])
    ties += sum(a[0] == b[0] for a, b in zip(history, history[1:]))
    events = [e for _, e in history]
    repeated += events.count(1) > 1
    resumed = [a for a, b, c in zip(events, events[1:], events[2:])
               if a in (2, 3, 5) and (b, c) == (0, 1)]
    if resumed or events == [0, 1, 5]:
        counts[len(resumed), events[-1] == 5] += 1
        interruptions.update(resumed)
print(json.dumps(dict(tasks=len(groups), rows=sum(map(len, groups.values())), repeated=repeated,
                      ties=ties, interruptions=interruptions,
                      counts=[[w, int(c), n] for (w, c), n in sorted(counts.items())])))
