import XCTest
@testable import NemuOki

final class ExceptionTests: XCTestCase {
    private let before = "2027-01-01T15:59:59Z"
    private let due = "2027-01-01T16:00:00Z"
    private let after = "2027-01-01T16:00:01Z"
    private let waiting = ResumePolicy.State(state: "waiting", remainingSteps: 2)

    private func step(_ state: ResumePolicy.State, _ kind: String, at now: String? = nil,
                      result: String? = nil, consumed: Bool = false) throws -> ResumePolicy.Output {
        let event = ResumePolicy.Event(id: kind, kind: kind, consumed: consumed, operationRef: result)
        let input = ResumePolicy.Input(snapshot: state, event: event, now: now ?? before)
        return try ResumePolicy.exception(input, owner: "queue", reason: "review", due: due)
    }

    func testDeadlineBindsWaitingUntilWakeOrNewFacts() throws {
        let bound = ResumePolicy.State(state: "waiting", remainingSteps: 2, wakeAt: due)
        for old in [nil, before, due, after] {
            var state = waiting
            state.wakeAt = old
            XCTAssertEqual(try step(state, "resume"), .init(state: bound, request: "none", reason: "early"))
            XCTAssertEqual(try step(state, "wake", at: due, consumed: true),
                           .init(state: state, request: "none", reason: "duplicate"))
            for now in [due, after] {
                XCTAssertEqual(try step(state, "wake", at: now),
                               .init(state: .init(state: "ready", remainingSteps: 1), request: "observe",
                                     reason: "wake", requestId: "wake/observe"))
            }
        }
        XCTAssertEqual(try step(bound, "facts"),
                       .init(state: .init(state: "ready", remainingSteps: 1), request: "observe",
                             reason: "refreshed", requestId: "facts/observe"))
        XCTAssertEqual(try step(bound, "cancel"),
                       .init(state: .init(state: "done", remainingSteps: 2), request: "none", reason: "cancelled"))
    }

    func testWithdrawalPreservesOriginalOperationThroughReplayAndLateReceipt() throws {
        let pending = ResumePolicy.State(state: "waiting", remainingSteps: 2, operationRef: "op")
        let checking = ResumePolicy.State(state: "reconciling", remainingSteps: 1, operationRef: "op")
        for kind in ["resume", "facts", "timeout"] {
            let output = try step(pending, kind, result: kind == "timeout" ? "op" : nil)
            XCTAssertEqual(output, .init(state: checking, request: "reconcile", reason: "unresolved",
                                          requestId: kind + "/reconcile"))
        }
        let closed = ResumePolicy.State(state: "done", remainingSteps: 1, operationRef: "op")
        XCTAssertEqual(try step(checking, "cancel"), .init(state: closed, request: "none", reason: "unresolved"))
        XCTAssertEqual(try step(closed, "cancel", consumed: true),
                       .init(state: closed, request: "none", reason: "duplicate"))
        XCTAssertEqual(try step(closed, "resume", at: after),
                       .init(state: closed, request: "none", reason: "unresolved"))
        XCTAssertThrowsError(try step(closed, "accepted", result: "other")) {
            XCTAssertEqual($0 as? ProductFailure, .stale)
        }
        let settled = ResumePolicy.State(state: "done", remainingSteps: 1)
        XCTAssertEqual(try step(closed, "accepted", result: "op"),
                       .init(state: settled, request: "none", reason: "accepted"))
        XCTAssertEqual(try step(settled, "accepted", result: "op", consumed: true),
                       .init(state: settled, request: "none", reason: "duplicate"))
        XCTAssertEqual(try step(pending, "confirmed_absent", result: "op"),
                       .init(state: .init(state: "waiting", remainingSteps: 2, wakeAt: due),
                             request: "none", reason: "early"))
    }

    func testExceptionCannotGrantBudgetOrReopenWork() throws {
        var empty = ResumePolicy.State(state: "waiting", remainingSteps: 0)
        XCTAssertEqual(try step(empty, "resume").state.wakeAt, due)
        let paused = ResumePolicy.State(state: "paused", remainingSteps: 0)
        XCTAssertEqual(try step(empty, "wake", at: due), .init(state: paused, request: "none", reason: "exhausted"))
        empty.operationRef = "op"
        let held = ResumePolicy.State(state: "paused", remainingSteps: 0, operationRef: "op")
        for state in [empty, held] {
            XCTAssertEqual(try step(state, "facts"), .init(state: held, request: "none", reason: "exhausted"))
        }
        let closed = ResumePolicy.State(state: "done", remainingSteps: 2)
        XCTAssertEqual(try step(closed, "facts"), .init(state: closed, request: "none", reason: "terminal"))
        XCTAssertEqual(try step(.init(state: "ready", remainingSteps: 1), "resume").request, "observe")
    }

    func testExchangeAndReplayRequireTheBoundDeadline() throws {
        let output = try step(waiting, "resume")
        var input = ResumePolicy.Input(snapshot: waiting, event: .init(id: "resume", kind: "resume", consumed: false),
                                       now: before)
        XCTAssertThrowsError(try ResumePolicy.verifyRecordedStep(input, after: waiting, recorded: .success(output))) {
            XCTAssertEqual($0 as? ProductFailure, .invalid)
        }
        input.snapshot.wakeAt = due
        let context = ProductContext(requestId: "r", scopeRef: "scope", workId: "work", revision: "v2")
        let port = ProductPort<ResumePolicy> { Product.respond($0) }
        XCTAssertEqual(try port.call(input, context: context), output)
        XCTAssertEqual(try ResumePolicy.verifyRecordedStep(input, after: input.snapshot, recorded: .success(output)),
                       output.state)
    }

    func testBindingCannotHideInvalidInput() throws {
        var input = ResumePolicy.Input(snapshot: waiting, event: .init(id: "e", kind: "resume", consumed: false),
                                       now: before)
        func reject(_ owner: String, _ reason: String, _ time: String, line: UInt = #line) {
            XCTAssertThrowsError(try ResumePolicy.exception(input, owner: owner, reason: reason, due: time),
                                 line: line) { XCTAssertEqual($0 as? ProductFailure, .invalid, line: line) }
        }
        for bad in ["", "a b", "K", String(repeating: "x", count: 257)] {
            reject(bad, "review", due)
            reject("queue", bad, due)
        }
        for bad in ["2027-02-29T16:00:00Z", "2027-01-01T16:00:00+00:00", ""] {
            reject("queue", "review", bad)
        }
        input.snapshot.wakeAt = "invalid"
        reject("queue", "review", due)
        input.snapshot = waiting
        input.event = .init(id: "r", kind: "timeout", consumed: true)
        reject("queue", "review", due)
    }
}
