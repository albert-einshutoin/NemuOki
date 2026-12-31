"""Paired runs. The counter oracle is independent of both engines."""
from collections import Counter
import json
from pathlib import Path
import statistics
import subprocess
import sys
import time


def expected(traces):
    for trace in traces:
        budget = trace['budget']
        calls = 0
        for event in trace['events']:
            if event['kind'] in ('timeout', 'wake'):
                calls += 1
            remaining = str(max(budget - calls, 0))
            if event['kind'] in ('cancel', 'accepted'):
                yield ['done', 'op1' if event['kind'] == 'cancel' else '', remaining, '']
            elif calls <= budget:
                yield ['reconciling', 'op1', remaining, event['id'] + '/reconcile']
            else:
                yield ['paused', 'op1', remaining, '']


binary, corpus = sys.argv[1:]
raw = Path(corpus).read_bytes()
traces = json.loads(raw)
oracle = list(expected(traces))
commands = {'swift': [binary], 'xstate': ['node', 'research/recovery/xstate.cjs']}
checks = Counter()
results = {}
for mode in ('live', 'restore', 'invoke'):
    for iteration in range(3):
        for name in (list(commands)[::(-1)**iteration] if mode != 'invoke' else ['xstate']):
            start = time.perf_counter_ns()
            run = subprocess.run(commands[name] + [mode], input=raw, stdout=subprocess.PIPE,
                                 timeout=60, check=True)
            wall = time.perf_counter_ns() - start
            result = json.loads(run.stdout)
            rows = result.pop('rows')
            if rows != oracle:
                i = next((j for j, pair in enumerate(zip(rows, oracle)) if pair[0] != pair[1]), -1)
                raise ValueError((name, mode, len(rows), i, rows[i:i+1], oracle[i:i+1]))
            result['wall'] = wall
            key = name + '-' + mode
            results.setdefault(key, []).append(result)
            checks[key] += len(rows)
for key, runs in results.items():
    if len({(r['bytes'], r['peak'], r.get('starts')) for r in runs}) != 1:
        raise ValueError('varying state or invocation count')
    times = [r['ns'] for r in runs]
    print(key, 'ms', [round(ns/1e6, 2) for ns in times],
          'steps/s', round(len(oracle)*1e9/statistics.median(times)),
          'prepare/wall ms', [round(statistics.median(r[k] for r in runs)/1e6, 2)
                              for k in ('prepare', 'wall')],
          'bytes/peak/starts', runs[0]['bytes'], runs[0]['peak'], runs[0].get('starts'), file=sys.stderr)
print(json.dumps(dict(traces=len(traces), steps=len(oracle), budget=traces[0]['budget'],
                      requests=sum(bool(r[-1]) for r in oracle), checks=checks, results=results)))
