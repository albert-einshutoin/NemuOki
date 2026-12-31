"""Offline checks on normalized synthetic traces. The C library returns only E5 tags."""
from collections import defaultdict, deque
import ctypes
import json
from pathlib import Path
import sys


def word(s, e):
    timer = 0 if not s & 16 else (1 if e & 64 else 2)
    return ((s & 7) | ((e & 15) << 3) | ((s & 8) << 4) | ((e & 48) << 4)
            | (timer << 10) | ((e >> 7) << 12) | ((s >> 5) << 21))


def explore(edges, mutant):
    # Start with a pending operation and two units. Stop at fresh matching evidence.
    start = 2 + 8 + 2 * 32
    queue = deque([(start, [])])
    seen = {start}
    checked = 0
    while queue:
        state, path = queue.popleft()
        if state not in edges:
            raise ValueError("transition leaves grid")
        for event, value in edges[state].items():
            kind = event & 7
            if kind in (5, 6) and not event & 8 and (event >> 4) & 3 == 1:
                continue
            checked += 1
            tag, after = value & 15, value >> 4
            if mutant == "retry" and kind == 4 and tag == 13:
                tag = 15
            if mutant == "loss" and state & 7 == 3 and kind == 3 and tag == 8:
                after &= ~8
            if not after & 8 or tag in (11, 12, 15):
                return {"counterexample": path + [event]}
            if after not in seen:
                seen.add(after)
                queue.append((after, path + [event]))
    return {"states": len(seen), "edges": checked}


cases, lib = sys.argv[1:]
branch = ctypes.CDLL(lib).c_branch
branch.argtypes, branch.restype = [ctypes.c_uint64], ctypes.c_int32
edges = defaultdict(dict)
count = 0
for row in Path(cases).read_text().splitlines():
    group, *words = row.split()
    state, *pairs = map(int, words)
    for event, value in zip(pairs[::2], pairs[1::2]):
        if branch(word(state, event)) != value & 15:
            raise ValueError((group, state, event, value))
        if group == "grid" and edges[state].setdefault(event, value) != value:
            raise ValueError("ambiguous edge")
        state = value >> 4
        count += 1
results = {m: explore(edges, m) for m in ("original", "retry", "loss")}
if (count != 10175 or "counterexample" in results["original"]
        or len(results["retry"]["counterexample"]) != 1 or len(results["loss"]["counterexample"]) != 2):
    raise ValueError(results)
print(json.dumps({"checkedTags": count, "search": results}))
