"""Replay synthetic failures through the release CLI. No host database or external actions."""
import argparse
from collections import Counter
from itertools import permutations, product
import json
from pathlib import Path
import subprocess

if __package__:
    from .cli_io import single
else:
    from cli_io import single


def check(actual, expected, where):
    if actual != expected:
        raise ValueError(f'{where}: expected {expected!r}, got {actual!r}')


def initial(budget):
    return dict(state='awaiting_result', remainingSteps=budget, operationRef='op1')


def step(cli, state, event, index):
    ids = dict(schema='loop/step/v1', requestId=f'r{index}', scopeRef='scope', workId='work')
    request = dict(ids, revision=f'v{index}', input=dict(
        snapshot=state, event=event, now='2026-12-23T06:00:00Z'))
    # Every child exits. Only the explicit checkpoint crosses the process boundary.
    reply = single(cli, json.dumps(request).encode() + b'\n')
    payload = 'error' if 'error' in reply else 'output'
    result = reply.pop(payload)
    check(reply, dict(ids, expectedRevision=request['revision']), event)
    if payload == 'error':
        check(result, dict(code='stale', reason='stale'), event)
        return 'stale'
    return result


def replay(cli, budget, sequence):
    state = initial(budget)
    seen, rows = set(), []
    for i, token in enumerate(sequence):
        kind = dict(T='timeout', W='wake', X='wake', C='cancel', A='accepted',
                    B='accepted', N='confirmed_absent')[token]
        event = dict(id=token, kind=kind, consumed=token in seen)
        if token in 'TABN':
            event['operationRef'] = 'op2' if token == 'B' else 'op1'
        result = step(cli, state, event, i)
        if result != 'stale':
            if event['consumed']:
                check(result, dict(state=state, request='none', reason='duplicate'), sequence)
            state = result['state']
            seen.add(token)
        rows.append(dict(event=event, state=state, result=result))
    return rows


def histories(cli):
    for budget, order, same in product((0, 2, 3), permutations('WXC'), (False, True)):
        middle = ''.join(order)
        sequence = 'T' + (middle.replace('X', 'W') if same else middle) + 'BAA'
        rows = replay(cli, budget, sequence)
        # Independent prefix oracle. Count unique causes before cancellation, capped by budget.
        for i, row in enumerate(rows[:4]):
            prefix = sequence[:i+1].split('C')[0]
            used = min(len(set(prefix)), budget)
            closed = i > middle.index('C')
            status = 'done' if closed else ('paused' if len(set(prefix)) > budget else 'reconciling')
            expected = dict(state=status, remainingSteps=budget-used, operationRef='op1')
            event = row['event']
            emitted = not closed and not event['consumed'] and len(set(prefix)) <= budget
            reason = 'duplicate' if event['consumed'] else ('exhausted' if status == 'paused' else 'unresolved')
            output = dict(state=expected, request='reconcile' if emitted else 'none', reason=reason)
            if emitted:
                output['requestId'] = event['id'] + '/reconcile'
            check(row['result'], output, (budget, sequence, i))
        check(rows[4]['result'], 'stale', sequence)
        final = dict(state='done', remainingSteps=rows[3]['state']['remainingSteps'])
        check(rows[5]['result'], dict(state=final, request='none', reason='accepted'), sequence)
        check(rows[6]['result'], dict(state=final, request='none', reason='duplicate'), sequence)
        yield dict(budget=budget, rows=rows)


def checkpoint_differences(saved, committed, start):
    """Audit one synthetic segment before dispatch, independently of the saved indices."""
    consumed, pending = {}, []
    for row in committed:
        event, result = row['event'], row['result']
        key = event['id']
        contents = (event['kind'], event.get('operationRef'))
        check(event['consumed'], key in consumed, key)
        if key in consumed:
            check(contents, consumed[key], key)
        if result == 'stale':
            continue
        consumed[key] = contents
        if result['request'] != 'none':
            pending.append(key + '/' + result['request'])
    expected = dict(state=committed[-1]['state'] if committed else start,
                    consumed=list(consumed), pending=pending)
    return [k for k in expected if saved.get(k) != expected[k]]


def check_cuts(cli, timeout):
    first = timeout['result']
    full = dict(state=first['state'], consumed=['T'], pending=[first['requestId']])
    before = dict(state=initial(3), consumed=[], pending=[])
    cuts = dict(before=before, full=full, noQueue=dict(full, pending=[]), noSeen=dict(full, consumed=[]))
    findings = {}
    for name, saved in cuts.items():
        checkpoint = json.loads(json.dumps(saved))
        committed = name != 'before'
        missing = checkpoint_differences(checkpoint, [timeout] if committed else [], initial(3))
        event = dict(timeout['event'], consumed='T' in checkpoint['consumed'])
        result = step(cli, checkpoint['state'], event, int(committed))
        pending = checkpoint['pending'] + ([result['requestId']] if result['request'] != 'none' else [])
        if event['consumed']:
            check(result, dict(state=first['state'], request='none', reason='duplicate'), name)
        else:
            remaining = 1 if committed else 2
            check(result, dict(first, state=dict(first['state'], remainingSteps=remaining)), name)
        findings[name] = [missing, pending]
    delivery = 'T/reconcile'
    check(findings, dict(before=[[], [delivery]], full=[[], [delivery]],
                         noQueue=[['pending'], []], noSeen=[['consumed'], [delivery, delivery]]), 'cuts')
    return findings


def receipt_bounds(receipts):
    # Only the final response to a matching, fresh accepted event is graded here.
    labels = Counter('U' if r is None else 'F' if r == 'stale' else 'P' for r in receipts)
    for r in receipts:
        if r is not None and r != 'stale':
            check(r['reason'], 'accepted', 'receipt')
            check(r['request'], 'none', 'receipt')
            check(r['state']['state'], 'done', 'receipt')
            check('operationRef' in r['state'], False, 'receipt')
    n = len(receipts)
    bounds = [labels['P'], labels['P'] + labels['U'], n] if n else None
    return dict(labels), bounds


def verify(cli, compare):
    traces = list(histories(cli))
    check(len(traces), 36, 'histories')
    for trace in traces:
        rows = trace['rows']
        start = initial(trace['budget'])
        successful = [r for r in rows if r['result'] != 'stale']
        saved = dict(state=rows[-1]['state'],
                     consumed=[r['event']['id'] for r in successful if not r['event']['consumed']],
                     pending=[r['result']['requestId'] for r in successful if 'requestId' in r['result']])
        check(checkpoint_differences(saved, rows, start), [], 'committed records')
        old = dict(saved, state=rows[3]['state'])
        check(checkpoint_differences(old, rows, start), ['state'], 'old state')
    cuts = check_cuts(cli, next(t['rows'][0] for t in traces if t['budget'] == 3))
    good, early, late = [replay(cli, 3, s) for s in ('TWCA', 'TNCA', 'TCWA')]
    check(early[1]['result']['request'], 'observe', 'premature absence')
    check(good[-1]['state'], early[-1]['state'], 'same end state')
    receipts = [r[-1]['result'] for r in (good, early, late)]
    check(receipts[1], 'stale', 'late receipt after premature absence')
    check(receipt_bounds(receipts), (dict(P=2, F=1), [2, 2, 3]), 'complete')
    check(receipt_bounds(receipts[:2]+[None]), (dict(P=1, F=1, U=1), [1, 2, 3]), 'missing success')
    check(receipt_bounds([receipts[0], None, receipts[2]]), (dict(P=2, U=1), [2, 3, 3]), 'missing failure')
    check(receipt_bounds([None, receipts[1], None]), (dict(U=2, F=1), [0, 2, 3]), 'visible violation')
    check(receipt_bounds([]), ({}, None), 'no evidence')
    actions = sum(r['result'] != 'stale' and r['result']['request'] == 'reconcile'
                  for t in traces for r in t['rows'])
    print(json.dumps(dict(traces=len(traces), steps=sum(len(t['rows']) for t in traces),
                          reconcile=actions, cuts=cuts, receiptTraces=3)), flush=True)
    if compare:
        script = Path(__file__).resolve().parents[2] / 'research/replay/xstate.cjs'
        subprocess.run(['node', str(script)], input=json.dumps(traces).encode(), check=True, timeout=30)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('cli')
    parser.add_argument('--compare-xstate', action='store_true')
    args = parser.parse_args()
    verify(args.cli, args.compare_xstate)
