// Synthetic probes from compare.py. The clock and occurrence ledger belong to the caller.
import Foundation

struct Probe: Decodable {
    let name, reason, now, activity: String
    let due, last: String?
    let attempts, limit, quiet: Int
    let consumed, pending: Bool
    let phase: String
}

let rows = try JSONDecoder().decode([Probe].self, from: FileHandle.standardInput.readDataToEndOfFile())
var results = [[String: String]]()
for row in rows {
    let state = ResumePolicy.State(state: row.phase, remainingSteps: 2, wakeAt: row.due,
                                   operationRef: row.pending ? "op" : nil)
    let event = ResumePolicy.Event(id: row.name, kind: "wake", consumed: row.consumed)
    let input = ResumePolicy.Input(snapshot: state, event: event, now: row.now)
    let context = ProductContext(requestId: row.name, scopeRef: "s", workId: "w", revision: "1")
    let original = try ProductPort<ResumePolicy>().call(input, context: context)
    let wire = try ProductPort<ResumePolicy> { Product.respond($0) }.call(input, context: context)
    precondition(wire == original)
    guard let reason = ResumePolicy.WaitReason(rawValue: row.reason) else { throw ProductFailure.invalid }
    let outcome = try ResumePolicy.assessReminder(
        input, reason: reason, due: row.due, lastActivity: row.activity,
        lastReminder: row.last, attempts: row.attempts, limit: row.limit, quietSeconds: row.quiet)
    let action: String
    switch outcome {
    case .wait: action = "wait"
    case .remind: action = "remind"
    case .stopped: action = "stopped"
    case .reevaluate: action = "reevaluate"
    case .step(let output):
        precondition(output == original)
        action = output.request
    }
    results.append(["name": row.name, "v1": original.request, "action": action])
}
FileHandle.standardOutput.write(try JSONEncoder().encode(results))
