"""Project the checksummed BPIC12 log to outcome and elapsed-day counts only."""
from collections import Counter
from datetime import datetime
import gzip
import hashlib
import io
import json
import sys
import xml.etree.ElementTree as ET

raw = sys.stdin.buffer.read(6_000_001)
digest = hashlib.sha256(raw).hexdigest()
if digest != "5cd9cc16b9bcb20bd4aae45666a5d87479ddbf47e6371618b6ad217174cecdf3":
    raise ValueError("unexpected BPIC12 archive")
outcomes = {"A_ACTIVATED": "activated", "A_CANCELLED": "cancelled", "A_DECLINED": "declined"}
counts = Counter()
total = 0
for _, trace in ET.iterparse(gzip.GzipFile(fileobj=io.BytesIO(raw))):
    if trace.tag.rsplit("}", 1)[-1] != "trace":
        continue
    times, starts, ends = [], [], []
    for event in trace.findall("{*}event"):
        fields = {a.get("key"): a.get("value") for a in event
                  if a.get("key") in ("concept:name", "time:timestamp")}
        name = fields["concept:name"]
        t = datetime.fromisoformat(fields["time:timestamp"])
        if t.tzinfo is None:
            raise ValueError("ambiguous timestamp")
        times.append(t)
        if name == "A_SUBMITTED":
            starts.append(t)
        if name in outcomes:
            ends.append((t, outcomes[name]))
    if len(starts) != 1 or len(ends) > 1:
        raise ValueError("ambiguous application")
    total += len(times)
    end, label = ends[0] if ends else (max(times), "no_terminal")
    elapsed = end - starts[0]
    if elapsed.total_seconds() < 0:
        raise ValueError("negative duration")
    # Ceil to the first full-day boundary when the outcome could have been seen.
    day = elapsed.days + int(bool(elapsed.seconds or elapsed.microseconds))
    counts[(day, label)] += 1
    trace.clear()
if total != 262200 or sum(counts.values()) != 13087:
    raise ValueError("unexpected event or trace count")
print(json.dumps(dict(sha256=digest, events=total, counts=[[d, k, n] for (d, k), n in sorted(counts.items())])))
