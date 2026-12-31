// Project just the tested events onto E9's XState machine; retain its real snapshot.
const { createInterface } = require('node:readline')
const { createActor } = require('xstate')
const { makeMachine } = require('../replay/xstate.cjs')
let delivery
const machine = makeMachine(4, false, id => { delivery = id }, null)
createInterface({ input: process.stdin }).on('line', line => {
  const { request, saved } = JSON.parse(line)
  const { input, revision, ...fields } = request
  const event = input.event
  delivery = undefined
  const actor = createActor(machine, saved ? {snapshot: saved} : {}).start()
  actor.send({ ...event, type: event.kind })
  const { context, value } = actor.getSnapshot()
  const phase = ['resolved', 'cancelled'].includes(value) ? 'done' : value
  const state = {state: phase, remainingSteps: context.remainingSteps}
  if (context.operationRef) state.operationRef = context.operationRef
  const reason = event.consumed ? 'duplicate' : value === 'resolved' ? 'accepted'
    : value === 'paused' ? 'exhausted' : 'unresolved'
  const output = {state, reason, request: delivery ? 'reconcile' : 'none', requestId: delivery}
  const reply = {...fields, expectedRevision: revision, output}
  const snapshot = actor.getPersistedSnapshot()
  actor.stop()
  process.stdout.write(JSON.stringify({reply, snapshot}) + '\n')
})
