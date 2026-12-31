import Foundation

// Golden traces. A case contains one initial state, then pairs of event and expected result.
typealias Input = ResumePolicy.Input
typealias State = ResumePolicy.State
typealias Event = ResumePolicy.Event
let states = ["waiting", "ready", "awaiting_result", "reconciling", "paused", "done"]
let kinds = ["resume", "wake", "facts", "cancel", "timeout", "accepted", "confirmed_absent"]
let now = "2026-12-23T06:05:00Z"
let frames = CommandLine.arguments.dropFirst() == ["--frames"]

func pack(_ s: State) -> Int {
    states.firstIndex(of: s.state)! + (s.operationRef == nil ? 0 : 8)
        + (s.wakeAt == nil ? 0 : 16) + 32 * s.remainingSteps
}

struct Fixture: Decodable {
    let input: Input
    let output: ResumePolicy.Output?
    let error: ProductFailure?
}

func trace(_ group: String, _ initial: State, _ events: [(Event, String)], fixture: Fixture? = nil) throws {
    var s = initial
    var row = [group, String(pack(s))]
    for (index, item) in events.enumerated() {
        let (event, time) = item
        let input = Input(snapshot: s, event: event, now: time)
        let raw = try ProductWire.encode(ProductWire.Request(schema: ResumePolicy.schema, requestId: event.id,
            scopeRef: "local", workId: group, revision: "v\(index)", input: input))
        let reply = Product.respond(raw)
        let frame = try ProductWire.decode(ProductWire.Response<ResumePolicy.Output>.self, from: reply)
        let record: Result<ResumePolicy.Output, ProductFailure>
        switch (frame.output, frame.error) {
        case let (o?, nil): record = .success(o)
        case let (nil, error?): record = .failure(error.code)
        default: fatalError("missing or ambiguous receipt")
        }
        let next = try ResumePolicy.verifyRecordedStep(input, after: s, recorded: record)
        if frames {
            print(String(decoding: raw, as: UTF8.self), String(decoding: reply, as: UTF8.self), separator: "\t")
        }
        let ref = event.operationRef == nil ? 0 : (event.operationRef == initial.operationRef ? 1 : 2)
        let early = initial.wakeAt.map { time < $0 } ?? false
        var code = kinds.firstIndex(of: event.kind)! + (event.consumed ? 8 : 0)
        code += ref * 16 + (early ? 64 : 0) + 128 * event.id.utf8.count
        let tag: Int
        switch record {
        case .success(let o):
            if let fixture { precondition(o == fixture.output && fixture.error == nil) }
            precondition(o.state.operationRef == nil || o.state.operationRef == s.operationRef)
            precondition(o.state.wakeAt == nil || o.state.wakeAt == s.wakeAt)
            switch (o.request, o.reason) {
            case ("none", "duplicate"): tag = 3
            case ("none", "terminal"): tag = 4
            case ("none", "cancelled"): tag = 5
            case ("none", "early"): tag = 6
            case ("none", "waiting"): tag = 7
            case ("none", "unresolved"): tag = 8
            case ("none", "accepted"): tag = 9
            case ("none", "exhausted"): tag = s.state == "paused" && s.operationRef != nil ? 14 : 10
            case ("observe", "wake"): tag = 11
            case ("observe", "refreshed"): tag = 12
            case ("reconcile", "unresolved"): tag = 13
            default: fatalError("unexpected output")
            }
            precondition(o.requestId == (o.request == "none" ? nil : event.id + "/" + o.request))
        case .failure(let f):
            if let fixture { precondition(f == fixture.error && fixture.output == nil) }
            switch f {
            case .invalid: tag = 0
            case .stale: tag = 1
            case .limit: tag = 2
            default: fatalError("unexpected failure")
            }
        }
        s = next
        row += [String(code), String(pack(s) * 16 + tag)]
    }
    if !frames { print(row.joined(separator: " ")) }
}

let fixtures = try JSONDecoder().decode([Fixture].self, from: FileHandle.standardInput.readDataToEndOfFile())
precondition(fixtures.count == 37)
for f in fixtures {
    try trace("fixtures", f.input.snapshot, [(f.input.event, f.input.now)], fixture: f)
}

func ev(_ kind: String, _ id: String, _ ref: String? = nil, duplicate: Bool = false) -> Event {
    Event(id: id, kind: kind, consumed: duplicate, operationRef: ref)
}
let timeout = ev("timeout", "t", "op1")
let duplicate = ev("timeout", "t", "op1", duplicate: true)
let stale = ev("accepted", "a2", "op2")
let wake = ev("wake", "w"), resume = ev("resume", "r"), facts = ev("facts", "f")
let cancel = ev("cancel", "c")
func timed(_ events: [Event]) -> [(Event, String)] {
    events.enumerated().map { ($1, String(format: "2026-12-23T%02d:%02d:00Z", 6 + $0 / 12, $0 % 12 * 5)) }
}

for n in [0, 1, 2, 4, 100000] {
    let s = State(state: "awaiting_result", remainingSteps: n, operationRef: "op1")
    for kind in ["accepted", "confirmed_absent"] {
        let last = ev(kind, "z", "op1")
        let again = ev(kind, "z", "op1", duplicate: true)
        for j in [-1, 2, 3] {
            var sequence = [timeout, duplicate, wake, resume, facts, stale, last]
            if j >= 0 { sequence[j] = cancel }
            try trace("recovery", s, timed(sequence))
        }
        // Same deliveries, changing whether the result precedes timeout or cancellation.
        for sequence in [[timeout, last, cancel], [last, timeout, cancel], [cancel, timeout, last],
                         [timeout, cancel, last], [cancel, last, timeout], [last, cancel, timeout]] {
            try trace("order", s, timed(sequence + [again, stale, resume]))
        }
        try trace("paused", State(state: "paused", remainingSteps: n, wakeAt: now, operationRef: "op1"),
                  timed([timeout, duplicate, facts, resume, stale, last, ev("facts", "f2")]))
        let wait = (0..<64).map { ev($0 % 2 == 0 ? "wake" : "resume", "d\($0)") }
        try trace("delay", s, timed([timeout] + wait + [stale, last, again]))
        try trace("duplicates", s, timed([timeout] + Array(repeating: duplicate, count: 64) + [last, again]))
        // Shape error, mismatched op, and failed delivery-ID construction must not commit.
        let bad = ev("accepted", "bad", nil, duplicate: true)
        let long = ev("timeout", String(repeating: "x", count: 247), "op1")
        try trace("failure", s, timed([bad, stale, long, timeout, cancel, last]))
    }
}

for phase in states {
    for kind in kinds {
        for consumed in [false, true] {
            for op: String? in [nil, "op1"] {
                for ref: String? in [nil, "op1", "op2"] {
                    for deadline: String? in [nil, "2026-12-23T06:05:01Z", now, "2026-12-23T06:04:59Z"] {
                        for n in [0, 1, 2, 100000] {
                            let s = State(state: phase, remainingSteps: n, wakeAt: deadline, operationRef: op)
                            try trace("grid", s, [(ev(kind, "e", ref, duplicate: consumed), now)])
                        }
                    }
                }
            }
        }
    }
}
for length in [1, 246, 247, 248, 249, 256] {
    for op: String? in [nil, "op1"] {
        for n in [0, 1] {
            let s = State(state: "ready", remainingSteps: n, operationRef: op)
            try trace("length", s, [(ev("resume", String(repeating: "x", count: length)), now)])
        }
    }
}
