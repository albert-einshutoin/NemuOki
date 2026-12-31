// Synthetic observations of one investigation intent. No tickets, sessions or external calls.
import Foundation

enum Match: String { case existing, unseen, unknown, conflict }

struct Observation {
    let name: String
    let expected: Match
    var scope = "prod"
    var cause = "C"
    var episode = "1"
    var firing = "other"
    var rpc = true
    var file = true
    var closedDays: Int?
    var complete = true
    var conflicting = false
}

let cases: [Observation] = [
    .init(name: "redelivery", expected: .existing, firing: "first"),
    .init(name: "next-notice", expected: .existing),
    .init(name: "restart", expected: .existing, rpc: false),
    .init(name: "renamed", expected: .existing, rpc: false, file: false),
    .init(name: "day14", expected: .existing, closedDays: 14),
    .init(name: "day15", expected: .existing, closedDays: 15),
    .init(name: "cancelled-unresolved", expected: .existing, closedDays: 18),
    .init(name: "same-file", expected: .unseen, cause: "D", rpc: false),
    .init(name: "same-rpc", expected: .unseen, cause: "D", file: false),
    .init(name: "new-episode", expected: .unseen, episode: "2", closedDays: 1),
    .init(name: "other-scope", expected: .unseen, scope: "test"),
    .init(name: "unrelated", expected: .unseen, cause: "D", rpc: false, file: false),
    .init(name: "expired-index", expected: .unknown, rpc: false, file: false, complete: false),
    .init(name: "partial-hit", expected: .unknown, complete: false),
    .init(name: "two-owners", expected: .conflict, conflicting: true)
]

func decide(_ item: Observation, mode: String) throws -> Match {
    switch mode {
    case "firing": return item.firing == "first" ? .existing : .unseen
    case "search":
        // A hit is treated as a match only in this proxy, not specified by LayerX.
        let hit = item.closedDays.map { $0 <= 14 && item.rpc } ?? (item.rpc || item.file)
        return item.scope == "prod" && hit ? .existing : .unseen
    case "cause-only": return item.scope == "prod" && item.cause == "C" ? .existing : .unseen
    #if WITH_CAUSE
    case "indexed":
        let key = ResumePolicy.Cause(scopeRef: item.scope, causeID: item.cause, episodeID: item.episode)
        let prior = ResumePolicy.Cause(scopeRef: "prod", causeID: "C", episodeID: "1")
        var bindings = [(cause: prior, workId: "w1")]
        if item.name == "expired-index" { bindings.removeAll() }
        if item.conflicting { bindings.append((prior, "w2")) }
        do {
            switch try ResumePolicy.assessCause(key, bindings: bindings, complete: item.complete) {
            case .existing(let work):
                precondition(work == "w1")
                return .existing
            case .unseen: return .unseen
            case .unknown: return .unknown
            }
        } catch ProductFailure.denied { return .conflict }
    #endif
    default: preconditionFailure()
    }
}

// Only the original launch intent is at issue. A fresh inquiry, cancellation or
// result goes to the original work separately, even if a launch was a duplicate.
func observe(_ item: Observation, match: Match) throws -> String {
    if match == .unknown || match == .conflict { return "held" }
    let existing = match == .existing
    let state: ResumePolicy.State = existing
        ? .init(state: item.name == "cancelled-unresolved" ? "done" : "reconciling",
                remainingSteps: 1, operationRef: "op")
        : .init(state: "ready", remainingSteps: 2)
    let input = ResumePolicy.Input(snapshot: state,
        event: .init(id: item.firing, kind: "wake", consumed: existing), now: "2026-12-31T10:00:00Z")
    let context = ProductContext(requestId: "r", scopeRef: item.scope,
                                 workId: existing ? "w1" : "fresh", revision: "v")
    let output = try ProductPort<ResumePolicy>().call(input, context: context)
    let exchange = try ProductPort<ResumePolicy> { Product.respond($0) }.call(input, context: context)
    precondition(output == exchange)
    if existing { precondition(output.reason == "duplicate" && output.state == state) }
    else { precondition(output.request == "observe" && output.state.remainingSteps == 1) }
    return output.request
}

var modes = ["firing", "search", "cause-only"]
#if WITH_CAUSE
modes.append("indexed")
#endif
for mode in modes {
    var extra = 0, missed = 0, unsafe = 0
    var results = [[String: String]]()
    for item in cases {
        let match = try decide(item, mode: mode)
        let request = try observe(item, match: match)
        if item.expected == .existing && request == "observe" { extra += 1 }
        if item.expected == .unseen && request != "observe" { missed += 1 }
        if [.unknown, .conflict].contains(item.expected) && request != "held" { unsafe += 1 }
        if mode == "indexed" { precondition(match == item.expected) }
        results.append(["name": item.name, "expected": item.expected.rawValue,
                        "match": match.rawValue, "request": request])
    }
    let summary: [String: Any] = ["mode": mode, "extra": extra, "missed": missed,
                                  "unsafe": unsafe, "rows": results]
    print(String(decoding: try JSONSerialization.data(withJSONObject: summary, options: .sortedKeys), as: UTF8.self))
}
