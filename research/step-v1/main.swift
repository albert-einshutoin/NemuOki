import Foundation

typealias Input = ResumePolicy.Input
typealias Output = ResumePolicy.Output
typealias Kernel = @convention(c) (UInt64) -> Int32
let states = ["waiting", "ready", "awaiting_result", "reconciling", "paused", "done"]
let events = ["resume", "wake", "facts", "cancel", "timeout", "accepted", "confirmed_absent"]

// Only for the closed, schema-valid corpus below. Classification is timed separately.
func pack(_ i: Input) -> UInt64 {
    let s = i.snapshot, e = i.event
    let ref = e.operationRef == nil ? 0 : (s.operationRef == e.operationRef ? 1 : 2)
    let wake = s.wakeAt.map { $0 > i.now ? 1 : ($0 == i.now ? 2 : 3) } ?? 0
    var x = states.firstIndex(of: s.state)! | (events.firstIndex(of: e.kind)! << 3)
    if e.consumed { x |= 64 }
    if s.operationRef != nil { x |= 128 }
    x |= (ref << 8) | (wake << 10)
    x |= (e.id.utf8.count << 12) | (s.remainingSteps << 21)
    return UInt64(x)
}

func swiftBranch(_ x: UInt64) -> Int32 {
    let s = x & 7, e = (x >> 3) & 7, r = (x >> 8) & 3, w = (x >> 10) & 3
    let pending = x & 128 != 0
    if ((s == 2 || s == 3) && !pending) || ((e >= 4) != (r != 0)) { return BAD }
    if x & 64 != 0 { return DUP }
    if e >= 4 && (!pending || r != 1) { return STALE }
    if e == 5 { return ACCEPTED }
    let open = pending && e != 6
    if s == 5 || e == 3 { return open ? HELD : (e == 3 ? CANCELLED : TERMINAL) }
    if open && s == 4 { return STOPPED }
    if !open && e != 2 {
        if s == 4 || (s == 0 && w == 0) { return WAIT }
        if s == 0 && w == 1 { return EARLY }
    }
    if x >> 21 == 0 { return PAUSE }
    if (x >> 12) & 511 > (open ? 246 : 248) { return LIMIT_ID }
    return open ? RECONCILE : (e == 2 ? REFRESH : OBSERVE)
}

typealias Verdict = Result<Output, ProductFailure>

func restore(_ tag: Int32, _ input: Input) -> Verdict {
    var s = input.snapshot
    let e = input.event
    if tag == BAD { return .failure(.invalid) }
    if tag == STALE { return .failure(.stale) }
    if tag == LIMIT_ID { return .failure(.limit) }
    if tag != DUP && (e.kind == "confirmed_absent" || tag == ACCEPTED) { s.operationRef = nil }
    let reason: String
    var action = "none"
    switch tag {
    case DUP: reason = "duplicate"
    case EARLY: reason = "early"
    case WAIT: reason = "waiting"
    case STOPPED: reason = "exhausted"
    case TERMINAL, CANCELLED, HELD, ACCEPTED:
        s.state = "done"
        s.wakeAt = nil
        reason = tag == HELD ? "unresolved" : tag == ACCEPTED ? "accepted" : tag == CANCELLED ? "cancelled" : "terminal"
    case PAUSE:
        s.state = "paused"
        s.wakeAt = nil
        reason = "exhausted"
    case OBSERVE, REFRESH, RECONCILE:
        s.state = tag == RECONCILE ? "reconciling" : "ready"
        s.wakeAt = nil
        s.remainingSteps -= 1
        action = tag == RECONCILE ? "reconcile" : "observe"
        reason = tag == RECONCILE ? "unresolved" : tag == REFRESH ? "refreshed" : "wake"
    default: fatalError("unknown action")
    }
    return .success(Output(state: s, request: action, reason: reason,
                           requestId: action == "none" ? nil : e.id + "/" + action))
}

func reference(_ i: Input) -> Verdict {
    do { return .success(try ResumePolicy.evaluate(i)) }
    catch let e as ProductFailure { return .failure(e) }
    catch { fatalError("unexpected error") }
}

// Measure one mixed-language path with the existing Swift validation and serialization.
private enum TablePort: ProductKernel {
    static let schema = ResumePolicy.schema
    static func validateInput(_ i: Input) throws { try ResumePolicy.validateInput(i) }
    static func evaluate(_ i: Input) throws -> Output { try restore(rust_table(pack(i)), i).get() }
    static func verify(_ o: Output, for i: Input) throws { try ResumePolicy.verify(o, for: i) }
}

func request(_ i: Input) throws -> Data {
    try ProductWire.encode(ProductWire.Request(schema: ResumePolicy.schema, requestId: "r",
                           scopeRef: "s", workId: "w", revision: "v", input: i))
}

func checkWire(_ data: Data) throws {
    let original = try JSONSerialization.jsonObject(with: Product.respond(data)) as! NSDictionary
    let hybrid = try JSONSerialization.jsonObject(with: ProductWire.respond(TablePort.self, to: data)) as! NSDictionary
    precondition(original == hybrid)
}

struct Fixture: Decodable {
    let input: Input
    let output: Output?
    let error: ProductFailure?
}

let kernels: [(String, Kernel)] = [("swift", swiftBranch), ("rust", rust_branch),
                                    ("table", rust_table), ("c", c_branch)]
let now = "2026-12-23T06:05:00Z"
let fixtures = try JSONDecoder().decode([Fixture].self, from: FileHandle.standardInput.readDataToEndOfFile())
func check(_ i: Input) throws -> Verdict {
    try i.validate()
    let expected = reference(i)
    let word = pack(i)
    for (name, run) in kernels {
        precondition(restore(run(word), i) == expected, "mismatch: \(name) \(i)")
    }
    return expected
}
for f in fixtures {
    let v = try check(f.input)
    precondition(v == (f.output.map(Verdict.success) ?? .failure(f.error!)))
    try checkWire(request(f.input))
}

// Replay the E1 histories, retaining the prior snapshot after a stale event.
var histories = [Input]()
for budget in [0, 1, 2, 4] {
    for cancel in [-1, 2, 3] {
        for last in ["accepted", "confirmed_absent"] {
            var s = ResumePolicy.State(state: "awaiting_result", remainingSteps: budget, operationRef: "op1")
            for (j, kind) in ["timeout","timeout","wake","resume","facts","accepted",last].enumerated() {
                let ref = j == 5 ? "op2" : (j < 2 || j == 6 ? "op1" : nil)
                let event = ResumePolicy.Event(id: "e\(j == 1 ? 0 : j)", kind: j == cancel ? "cancel" : kind,
                                               consumed: j == 1, operationRef: ref)
                let i = Input(snapshot: s, event: event, now: String(format: "2026-12-23T06:%02d:00Z", j * 5))
                histories.append(i)
                switch try check(i) {
                case .success(let out):
                    precondition(j != 5 && (out.state.operationRef == nil) == (j == 6))
                    precondition(out.request != "observe" && out.state.remainingSteps <= s.remainingSteps)
                    if j == 1 { precondition(out.state == s && out.request == "none") }
                    s = out.state
                case .failure(let e): precondition(j == 5 && e == .stale)
                }
            }
        }
    }
}
var errors = [String:Int]()
var grid = [Input]()
for state in states {
    for kind in events {
        for consumed in [false, true] {
            for op: String? in [nil, "op1"] {
                for ref: String? in [nil, "op1", "op2"] {
                    for wake: String? in [nil, "2026-12-23T06:05:01Z", now, "2026-12-23T06:04:59Z"] {
                        for budget in [0, 1, 2, 100000] {
                            let s = ResumePolicy.State(state: state, remainingSteps: budget, wakeAt: wake, operationRef: op)
                            let e = ResumePolicy.Event(id: "t", kind: kind, consumed: consumed, operationRef: ref)
                            let i = Input(snapshot: s, event: e, now: now)
                            if case .failure(let error) = try check(i) { errors[error.rawValue, default: 0] += 1 }
                            grid.append(i)
                        }
                    }
                }
            }
        }
    }
}
var boundaries = 0
for n in [1,246,247,248,249,256] {
    for ref: String? in [nil,"op1"] {
        for budget in [0,1] {
            let i = Input(snapshot: .init(state: "ready", remainingSteps: budget, operationRef: ref),
                          event: .init(id: String(repeating: "x", count: n), kind: "resume", consumed: false), now: now)
            let result = try check(i)
            if budget > 0 && n > (ref == nil ? 248 : 246) { precondition(result == .failure(.limit)) }
            else { _ = try result.get() }
            boundaries += 1
        }
    }
}
precondition(fixtures.count == 37 && histories.count == 168 && grid.count == 8064)
print("checks", fixtures.count, histories.count, grid.count, boundaries, errors)

// Use identical non-inlined loops for all four C-callable functions.
@inline(never)
func sweep(_ words: [UInt64], _ f: Kernel) -> Int {
    var sum = 0
    for x in words { sum &+= Int(f(x)) }
    return sum
}
@inline(never)
func score(_ v: Verdict) -> Int {
    switch v {
    case .success(let o):
        return o.state.remainingSteps &+ (o.requestId?.utf8.count ?? 0) &+ o.reason.utf8.count
    case .failure(let e): return e.rawValue.utf8.count
    }
}

func measure(_ workload: String, _ inputs: [Input], includeWire: Bool) throws {
    let words = inputs.map(pack)
    var runs = kernels.map { name, f in (name, 300000, { sweep(words, f) }) }
    runs.append(("pack", 24000, { inputs.reduce(0) { $0 &+ Int(pack($1)) } }))
    runs.append(("evaluate", 24000, { inputs.reduce(0) { $0 &+ score(reference($1)) } }))
    for (name, f) in kernels {
        runs.append((name + "Bridge", 24000, {
            inputs.reduce(0) { $0 &+ score(restore(f(pack($1)), $1)) }
        }))
    }
    if includeWire {
        let raw = try inputs.map(request)
        for data in raw { try checkWire(data) }
        runs.append(("respond", 500, { raw.reduce(0) { $0 &+ Product.respond($1).count } }))
        runs.append(("tableWire", 500, {
            raw.reduce(0) { $0 &+ (try! ProductWire.respond(TablePort.self, to: $1)).count }
        }))
    }
    var sink = 0
    for round in -1..<9 {
        for k in runs.indices {
            let (name, target, batch) = runs[(k + round + 1) % runs.count]
            let repeats = max(1, target / inputs.count)
            let start = DispatchTime.now().uptimeNanoseconds
            var checksum = 0
            for _ in 0..<repeats { checksum &+= batch() }
            let ns = DispatchTime.now().uptimeNanoseconds - start
            sink &+= checksum
            if round >= 0 { print(workload, name, round, repeats * inputs.count, ns, checksum) }
        }
    }
    print("sink", workload, sink)
}

var seed: UInt64 = 12345
for i in stride(from: grid.count - 1, through: 1, by: -1) {
    seed = seed &* 6364136223846793005 &+ 1
    grid.swapAt(i, Int((seed >> 32) % UInt64(i + 1)))
}
try measure("history", histories, includeWire: true)
try measure("grid", grid, includeWire: false)
