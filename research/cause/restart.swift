// Three sequential, disposable processes. The harness owns storage and firing IDs.
// Each input comes from the previous process's synthetic checkpoint.
import Foundation

@main
struct Cut: Codable {
    let scope, cause, episode, work: String
    var state: ResumePolicy.State
    var consumed: Set<String> = []
    var pending: [String] = []

    mutating func step(_ kind: String, _ id: String, _ firing: String, operation: String? = nil) throws {
        let key = ResumePolicy.Cause(scopeRef: scope, causeID: cause, episodeID: episode)
        let next = ResumePolicy.Cause(scopeRef: scope, causeID: cause, episodeID: "second")
        let bindings = [(key, work), (next, "w2")]
        let target = ResumePolicy.Cause(scopeRef: "s", causeID: "c", episodeID: "first")
        let resolved = try ResumePolicy.assessCause(target, bindings: bindings, complete: true)
        guard case .existing(let original) = resolved, original == "w1" else { preconditionFailure() }
        let event = ResumePolicy.Event(id: id, kind: kind, consumed: consumed.contains(firing),
                                       operationRef: operation)
        let input = ResumePolicy.Input(snapshot: state, event: event, now: "2026-12-31T10:00:00Z")
        let context = ProductContext(requestId: id, scopeRef: scope, workId: original, revision: "v")
        let out = try ProductPort<ResumePolicy>().call(input, context: context)
        if event.consumed { precondition(out.state == state && out.reason == "duplicate") }
        state = out.state
        consumed.insert(firing)
        if let delivery = out.requestId { pending.append(delivery) }
    }

    static func main() throws {
        let phase = CommandLine.arguments[1]
        var cut: Cut
        if phase == "start" {
            cut = Cut(scope: "s", cause: "c", episode: "first", work: "w1",
                      state: .init(state: "awaiting_result", remainingSteps: 2, operationRef: "K"))
            try cut.step("timeout", "t", "lost", operation: "K")
            precondition(cut.pending == ["t/reconcile"] && cut.state.remainingSteps == 1)
        } else {
            cut = try JSONDecoder().decode(Cut.self, from: FileHandle.standardInput.readDataToEndOfFile())
            switch phase {
            case "resume":
                try cut.step("timeout", "alias", "lost", operation: "K")
                try cut.step("wake", "w", "round2")
                try cut.step("cancel", "c", "cancel")
                precondition(cut.state.operationRef == "K" && cut.consumed.count == 3)
            case "late":
                do {
                    try cut.step("accepted", "wrong", "wrong", operation: "new")
                    preconditionFailure("wrong operation accepted")
                } catch ProductFailure.stale {}
                try cut.step("accepted", "ok", "receipt", operation: "K")
                try cut.step("accepted", "again", "receipt", operation: "K")
                precondition(cut.state.operationRef == nil && cut.consumed.count == 4)
            default: preconditionFailure()
            }
            precondition(cut.state.state == "done" && cut.state.remainingSteps == 0)
            precondition(cut.pending == ["t/reconcile", "w/reconcile"])
        }
        FileHandle.standardOutput.write(try JSONEncoder().encode(cut))
    }
}
