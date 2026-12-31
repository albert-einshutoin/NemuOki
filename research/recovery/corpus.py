"""Expand counts into v1 input events. The timeout and late receipt are injected."""
import json
import sys

def traces(counts, budget):
    for wakes, cancel, count in counts:
        events = [dict(id="t", kind="timeout", operationRef="op1", consumed=False)]
        events.extend(dict(id=f"w{i}", kind="wake", consumed=False) for i in range(wakes))
        if cancel:
            events.extend([dict(id="c", kind="cancel", consumed=False),
                           dict(id="a", kind="accepted", operationRef="op1", consumed=False)])
        for _ in range(count):
            yield dict(budget=budget, events=events)

if __name__ == "__main__":
    print(json.dumps(list(traces(json.load(sys.stdin)["counts"], int(sys.argv[1]))), separators=(",", ":")))
