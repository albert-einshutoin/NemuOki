// Measurement only. Accepts the closed synthetic inputs emitted by golden --frames.
// No untrusted wire parsing, host operations, retries, or fallback to another kernel.
import { createInterface } from "node:readline"
import { writeSync } from "node:fs"
import { dlopen } from "bun:ffi"

const [dir, mode] = process.argv.slice(2)
let step
let native
if (mode === "moon" || mode === "instance") {
  const module = await WebAssembly.compile(await Bun.file(dir + "/step.wasm").arrayBuffer())
  const create = () => new WebAssembly.Instance(module).exports.step
  step = mode === "moon" ? create() : (s, e) => create()(s, e)
} else if (mode === "bend") {
  step = (await import(dir + "/step.mjs")).default.step
} else if (mode === "branch" || mode === "table") {
  native = dlopen(dir + "/replay.dylib", { [mode]: { args: ["u32", "u32"], returns: "u32" } })
  step = native.symbols[mode]
} else {
  throw Error("Unknown method")
}

const phases = ["waiting", "ready", "awaiting_result", "reconciling", "paused", "done"]
const kinds = ["resume", "wake", "facts", "cancel", "timeout", "accepted", "confirmed_absent"]
const reasons = ["invalid", "stale", "limit", "duplicate", "terminal", "cancelled", "early",
                 "waiting", "unresolved", "accepted", "exhausted", "wake", "refreshed",
                 "unresolved", "exhausted"]

function respond({schema, requestId, scopeRef, workId, revision, input}) {
  const {snapshot: s, event: e, now} = input
  const phase = phases.indexOf(s.state)
  const kind = kinds.indexOf(e.kind)
  if (phase < 0 || kind < 0 || !Number.isInteger(s.remainingSteps) ||
      s.remainingSteps < 0 || s.remainingSteps > 100000 || !/^[!-~]{1,256}$/.test(e.id))
    throw Error("Out of corpus")
  const ref = e.operationRef === undefined ? 0 : e.operationRef === s.operationRef ? 1 : 2
  const state = phase + (s.operationRef === undefined ? 0 : 8) +
                (s.wakeAt === undefined ? 0 : 16) + s.remainingSteps * 32
  const event = kind + (e.consumed ? 8 : 0) + ref * 16 +
                (s.wakeAt && now < s.wakeAt ? 64 : 0) + e.id.length * 128
  const word = step(state, event)
  const next = word >>> 4, tag = word & 15
  const reason = reasons[tag]
  const reply = {schema, requestId, scopeRef, workId, expectedRevision: revision}
  if (tag < 3) {
    if (next !== state) throw Error("State changed on failure")
    reply.error = {code: reason, reason}
  } else {
    const request = tag === 13 ? "reconcile" : tag === 11 || tag === 12 ? "observe" : "none"
    const saved = {state: phases[next & 7], remainingSteps: next >>> 5}
    if (next & 8) saved.operationRef = s.operationRef
    if (next & 16) saved.wakeAt = s.wakeAt
    if (!reason || !saved.state || ((next & 24) & ~state)) throw Error("Invalid result")
    reply.output = {state: saved, request, reason}
    if (request !== "none") reply.output.requestId = e.id + "/" + request
  }
  return reply
}

for await (const line of createInterface({input: process.stdin})) {
  writeSync(1, JSON.stringify(respond(JSON.parse(line))) + "\n")
}
native?.close()
