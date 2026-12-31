// Build together with the product sources, using one serialized trace corpus.
import Foundation

struct Trace: Decodable {
    let budget: Int
    let events: [ResumePolicy.Event]
}

func initial(_ budget: Int) -> ResumePolicy.State {
    .init(state: "awaiting_result", remainingSteps: budget, operationRef: "op1")
}

func input(_ state: ResumePolicy.State, _ event: ResumePolicy.Event) -> ResumePolicy.Input {
    .init(snapshot: state, event: event, now: "2026-12-23T06:00:00Z")
}

let started = DispatchTime.now().uptimeNanoseconds
let traces = try JSONDecoder().decode([Trace].self, from: FileHandle.standardInput.readDataToEndOfFile())
let prepared = DispatchTime.now().uptimeNanoseconds

func run(_ restore: Bool) throws -> [String: Any] {
    var outputs: [[String]] = []
    var bytes = 0, peak = 0
    let start = DispatchTime.now().uptimeNanoseconds
    for trace in traces {
        var state = initial(trace.budget)
        var saved = Data()
        for event in trace.events {
            if restore && !saved.isEmpty {
                state = try ProductWire.decode(ResumePolicy.State.self, from: saved)
            }
            let value = input(state, event)
            try ResumePolicy.validateInput(value)
            let output = try ResumePolicy.evaluate(value)
            try output.validate()
            state = output.state
            if restore {
                saved = try ProductWire.encode(state)
                bytes += saved.count
                peak = max(peak, saved.count)
            }
            outputs.append([state.state, state.operationRef ?? "", String(state.remainingSteps), output.requestId ?? ""])
        }
    }
    let elapsed = DispatchTime.now().uptimeNanoseconds - start
    return ["rows": outputs, "ns": elapsed, "prepare": prepared - started, "bytes": bytes, "peak": peak]
}

// Inject a second T before any cancellation. Verify complete committed records, including
// the incorrect case where the host has forgotten the first T but preserved its state.
func audit() throws -> [String: Int] {
    var counts: [String: Int] = [:]
    for trace in traces {
        for consumed in [false, true] {
            var events = Array(trace.events.prefix { $0.kind != "cancel" })
            var again = events[0]
            again.consumed = consumed
            events.append(again)
            var state = initial(trace.budget)
            var records: [(request: Data, response: Data)] = []
            for (index, event) in events.enumerated() {
                let value = input(state, event)
                let raw = try ProductWire.encode(ProductWire.Request(schema: ResumePolicy.schema, requestId: "r\(index)",
                    scopeRef: "s", workId: "w", revision: "v\(index)", input: value))
                let reply = Product.respond(raw)
                let frame = try ProductWire.decode(ProductWire.Response<ResumePolicy.Output>.self, from: reply)
                let output = frame.output!
                state = try ResumePolicy.verifyRecordedStep(value, after: state, recorded: .success(output))
                records.append((raw, reply))
                if index == events.count - 1 && output.request == "reconcile" {
                    counts[consumed ? "validExtra" : "invalidExtra", default: 0] += 1
                }
            }
            counts[consumed ? "valid" : "invalid", default: 0] += 1
            #if CHECK_HISTORY
            do {
                try Product.verifyReplay(records)
                precondition(consumed)
            } catch let error as Product.ReplayFailure {
                precondition(!consumed && error.index == records.count - 1 && error.reason == "stale")
                counts["rejected", default: 0] += 1
            }
            #endif
        }
    }
    return counts
}

let mode = CommandLine.arguments[1]
let result: Any
if mode == "audit" {
    result = try audit()
} else {
    precondition(mode == "live" || mode == "restore")
    result = try run(mode == "restore")
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
