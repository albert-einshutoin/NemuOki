const start = process.hrtime.bigint()
const fs = require('node:fs')
const { createActor } = require('xstate')
const { makeMachine } = require('../replay/xstate.cjs')
const mode = process.argv[2]
const traces = JSON.parse(fs.readFileSync(0, 'utf8'))
const rows = []
let bytes = 0, peak = 0, starts = 0
let delivery = ''
const machine = makeMachine(traces[0].budget, false,
  id => { delivery = id }, mode === 'invoke' ? () => { starts++ } : null)
const ready = process.hrtime.bigint()
for (const trace of traces) {
  let actor = createActor(machine).start()
  let saved
  for (const event of trace.events) {
    delivery = ''
    if (saved !== undefined) {
      actor.stop()
      actor = createActor(machine, { snapshot: JSON.parse(saved) }).start()
    }
    actor.send({ ...event, type: event.kind })
    const {value, context} = actor.getSnapshot()
    if (mode !== 'live') {
      saved = JSON.stringify(actor.getPersistedSnapshot())
      const length = Buffer.byteLength(saved)
      bytes += length
      peak = Math.max(peak, length)
    }
    const phase = ['cancelled', 'resolved'].includes(value) ? 'done' : value
    rows.push([phase, context.operationRef || '', String(context.remainingSteps), delivery])
  }
  actor.stop()
}
const ns = Number(process.hrtime.bigint() - ready)
process.stdout.write(JSON.stringify({rows, ns, prepare: Number(ready - start), bytes, peak, starts}))
