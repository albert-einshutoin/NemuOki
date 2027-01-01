import Foundation

struct Case: Decodable { let id, industry: String }

let cases = try JSONDecoder().decode([Case].self, from: FileHandle.standardInput.readDataToEndOfFile())
precondition(!cases.isEmpty && Set(cases.map(\.id)).count == cases.count)
let due = "2027-01-01T16:00:00Z"
let before = "2027-01-01T15:59:59Z"
let port = ProductPort<ResumePolicy> { Product.respond($0) }
var counts = [String: Int]()
for row in cases {
    let event = ResumePolicy.Event(id: row.id, kind: "resume", consumed: false)
    let context = ProductContext(requestId: row.id, scopeRef: "scope", workId: row.id, revision: "1")
    // Independent snapshots. This measures timing only, without interpreting business evidence.
    for wake in [nil, before, due] {
        let waiting = ResumePolicy.State(state: "waiting", remainingSteps: 2, wakeAt: wake)
        for now in [before, due] {
            var input = ResumePolicy.Input(snapshot: waiting, event: event, now: now)
            let key = now == before ? "early" : "due"
            let baseline = try ResumePolicy.evaluate(input)
            let original = try port.call(input, context: context)
            precondition(original == baseline)
            counts["v1." + key + "." + baseline.request, default: 0] += 1

            let output = try ResumePolicy.exception(input, owner: "queue." + row.id, reason: "review", due: due)
            input.snapshot.wakeAt = due
            let wire = try port.call(input, context: context)
            precondition(wire == output && output.request == (now == before ? "none" : "observe"))
            counts["exception." + key + "." + output.request, default: 0] += 1
        }
    }
}
print("cases=\(cases.count) jobs=\(Set(cases.map(\.id)).count) industries=\(Set(cases.map(\.industry)).count)")
for key in counts.keys.sorted() { print(key, counts[key]!) }
