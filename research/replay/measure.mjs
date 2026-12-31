import { dlopen } from "bun:ffi"
import assert from "node:assert/strict"

const dir = process.argv[2]
const clock = () => Bun.nanoseconds()
const initNs = {}
let t = clock()
const rows = (await Bun.file(dir + "/cases.txt").text()).trim().split("\n")
initNs.readLines = clock() - t
t = clock()
const groups = new Map()
for (const line of rows) {
  const [name, ...values] = line.split(" ")
  const data = Uint32Array.from(values, Number)
  assert(data.length >= 3 && data.length % 2 === 1)
  if (!groups.has(name)) groups.set(name, [])
  groups.get(name).push(data)
}
initNs.convert = clock() - t
t = clock()
const spec = { args: ["u32", "u32"], returns: "u32" }
const native = dlopen(dir + "/replay.dylib", { branch: spec, table: spec })
initNs.rustBoth = clock() - t
t = clock()
const wasm = await WebAssembly.instantiate(await Bun.file(dir + "/step.wasm").arrayBuffer(), {})
initNs.moon = clock() - t
t = clock()
const bend = (await import(dir + "/step.mjs")).default
initNs.bend = clock() - t
const methods = { branch: native.symbols.branch, table: native.symbols.table,
                  moon: wasm.instance.exports.step, bend: bend.step }

// The input passed to a candidate is always its own state. Read back every result.
function sweep(step, cases, repeats) {
  let sum = 0
  for (let n = 0; n < repeats; n++) {
    for (let j = 0; j < cases.length; j++) {
      const a = cases[j]
      let state = a[0]
      for (let i = 1; i < a.length; i += 2) {
        const value = step(state, a[i])
        state = value >>> 4
        sum = (Math.imul(sum, 31) + value) >>> 0
      }
    }
  }
  return sum
}

const workloads = {}
for (const [name, cases] of groups) {
  const tags = Array(15).fill(0)
  let count = 0
  for (const a of cases) {
    for (let i = 2; i < a.length; i += 2) {
      tags[a[i] & 15]++
      count++
    }
    for (const [method, step] of Object.entries(methods)) {
      let s = a[0]
      for (let i = 1; i < a.length; i += 2) {
        const v = step(s, a[i])
        assert.equal(v, a[i + 1], name + " " + method + " " + s + " " + a[i])
        s = v >>> 4
      }
    }
  }
  workloads[name] = { cases: cases.length, count, tags }
}
assert.equal(rows.length, 8255)
assert.equal(groups.size, 9)
const names = Object.keys(methods)
const samples = []
for (const [name, cases] of groups) {
  const {count} = workloads[name]
  const repeats = Math.ceil(50000 / count)
  let expected = 0
  for (let n = 0; n < repeats; n++) {
    for (const a of cases)
      for (let i = 2; i < a.length; i += 2) expected = (Math.imul(expected, 31) + a[i]) >>> 0
  }
  for (let round = -2; round < 9; round++) {
    for (let j = 0; j < names.length; j++) {
      const method = names[(j + round + names.length) % names.length]
      const start = clock()
      const checksum = sweep(methods[method], cases, repeats)
      const ns = clock() - start
      assert.equal(checksum, expected)
      if (round >= 0) samples.push({name, method, round, ns, count: count * repeats, checksum})
    }
  }
}
console.log(JSON.stringify({initNs, workloads, samples}))
native.close()
