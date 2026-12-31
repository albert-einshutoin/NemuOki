// Research only. Compare actual XState persistence, not a second v1 implementation.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const { assign, createActor, createMachine, fromCallback } = require('xstate')
const version = require('xstate/package.json').version
assert.equal(version, '5.19.2')

function makeMachine(budget, terminalCancel, onRequest, onStart) {
  const query = [
    { guard: ({ event }) => event.consumed },
    {
      guard: ({ context }) => context.remainingSteps > 0,
      target: 'reconciling', reenter: true,
      actions: [
        assign({ remainingSteps: ({ context }) => context.remainingSteps - 1 }),
        ({ event }) => onRequest(event.id + '/reconcile')
      ]
    },
    { target: 'paused' }
  ]
  const accept = {
    guard: ({ event, context }) => !event.consumed && event.operationRef === context.operationRef,
    actions: assign({ operationRef: () => null }),
    target: 'resolved'
  }
  const cancel = 'cancelled'
  return createMachine({
    context: { remainingSteps: budget, operationRef: 'op1' },
    initial: 'pending',
    states: {
      pending: { on: { timeout: query } },
      reconciling: {
        invoke: onStart ? { id: 'read', src: fromCallback(onStart) } : [],
        on: { wake: query, cancel, accepted: accept }
      },
      paused: { on: { cancel } },
      cancelled: terminalCancel ? { type: 'final' } : { on: { accepted: accept } },
      resolved: { type: 'final' }
    }
  })
}

module.exports = { makeMachine }

function run(traces, restore, terminalCancel) {
  let starts = 0, actions = 0, held = 0, matched = 0, steps = 0
  for (const { budget, rows } of traces) {
    const deliveries = []
    const machine = makeMachine(budget, terminalCancel, id => { actions++; deliveries.push(id) }, () => { starts++ })
    let actor = createActor(machine).start()
    for (const [i, { event, state, result }] of rows.entries()) {
      const before = deliveries.length
      if (restore && i > 0) {
        const snapshot = JSON.parse(JSON.stringify(actor.getPersistedSnapshot()))
        actor.stop()
        actor = createActor(machine, { snapshot }).start()
      }
      actor.send({ ...event, type: event.kind })
      const { value, context } = actor.getSnapshot()
      const projection = {
        state: ['cancelled', 'resolved'].includes(value) ? 'done' : value,
        remainingSteps: context.remainingSteps,
        ...(context.operationRef ? { operationRef: context.operationRef } : {})
      }
      const actual = deliveries.slice(before)
      const expected = result.request === 'reconcile' ? [result.requestId] : []
      assert.deepEqual(actual, expected)
      if (terminalCancel && i >= 5) {
        assert.deepEqual(projection, { ...state, operationRef: 'op1' })
      } else {
        assert.deepEqual(projection, state)
      }
      if (event.kind === 'cancel' && context.operationRef === 'op1') held++
      if (i === 5 && value === 'resolved' && context.operationRef === null) matched++
      steps++
    }
    actor.stop()
  }
  return { restore, terminalCancel, steps, actions, starts, held, matched }
}

if (require.main === module) {
  const traces = JSON.parse(fs.readFileSync(0, 'utf8'))
  assert.equal(traces.length, 36)
  const continuous = run(traces, false, false)
  const restored = run(traces, true, false)
  const terminal = run(traces, true, true)
  for (const run of [continuous, restored, terminal]) {
    assert.equal(run.held, traces.length)
    assert.equal(run.actions, 42)
  }
  assert.equal(continuous.starts, 42)
  assert.equal(restored.starts, 88)
  assert.equal(continuous.matched, traces.length)
  assert.equal(restored.matched, traces.length)
  assert.equal(terminal.matched, 0)
  console.log(JSON.stringify({ version, continuous, restored, terminal }))
}
