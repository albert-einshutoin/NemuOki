import XCTest
@testable import NemuOki

final class ScheduledWakeTests: XCTestCase {
    private let now = "2027-01-01T12:00:00Z"
    private let future = "2027-01-01T12:00:01Z"
    private let context = ProductContext(requestId: "req", scopeRef: "scope", workId: "work", revision: "v1")

    private func input(_ kind: String = "wake", consumed: Bool = false, state: String = "ready",
                       operation: String? = nil, result: String? = nil, steps: Int = 2) -> ResumePolicy.Input {
        .init(snapshot: .init(state: state, remainingSteps: steps, operationRef: operation),
              event: .init(id: "fire", kind: kind, consumed: consumed, operationRef: result), now: now)
    }

    private func assess(_ input: ResumePolicy.Input, enabled: Bool = true, expires: String? = nil,
                        complete: Bool = true) throws -> ResumePolicy.ScheduledWake {
        try ResumePolicy.assessScheduledWake(input, enabled: enabled, expiresAt: expires, ledgerComplete: complete)
    }

    func testFreshAutomaticWakeRequiresEnabledUnexpiredAndCompleteLedger() throws {
        let value = input()
        // v1 by itself has no enablement, expiry or ledger-completeness input.
        XCTAssertEqual(try ProductPort<ResumePolicy>().call(value, context: context).request, "observe")
        XCTAssertEqual(try assess(value, enabled: false), .disabled)
        XCTAssertEqual(try assess(value, expires: now), .expired)
        XCTAssertEqual(try assess(value, expires: "2027-01-01T11:59:59Z"), .expired)
        XCTAssertEqual(try assess(value, complete: false), .incomplete)
        for expiry in [nil, future] {
            let expected = try ProductPort<ResumePolicy> { Product.respond($0) }.call(value, context: context)
            XCTAssertEqual(expected.request, "observe")
            XCTAssertEqual(try assess(value, expires: expiry), .step(expected))
        }
    }

    func testResultUnknownAfterReadAndSendIsReconciledEvenAfterDisabling() throws {
        // The host commits a read observation, then records the outgoing operation before dispatch.
        let read = input("facts")
        let observed = try ProductPort<ResumePolicy>().call(read, context: context)
        XCTAssertEqual(observed.request, "observe")
        var snapshot = observed.state
        snapshot.operationRef = "sent"
        let pending = ResumePolicy.Input(snapshot: snapshot, event: input().event, now: now)
        let expected = try ProductPort<ResumePolicy> { Product.respond($0) }.call(pending, context: context)
        XCTAssertEqual(expected.request, "reconcile")
        XCTAssertEqual(expected.state.operationRef, "sent")
        for (enabled, expiry) in [(false, nil), (true, now), (false, now), (true, future)] {
            XCTAssertEqual(try assess(pending, enabled: enabled, expires: expiry), .step(expected))
            XCTAssertEqual(try assess(pending, enabled: enabled, expires: expiry, complete: false), .incomplete)
        }
        let duplicate = input(consumed: true, operation: "sent")
        let result = try ProductPort<ResumePolicy>().call(duplicate, context: context)
        XCTAssertEqual(result.reason, "duplicate")
        XCTAssertEqual(result.state.operationRef, "sent")
        XCTAssertEqual(try assess(duplicate, enabled: false, expires: now, complete: false), .step(result))
    }

    func testCancellationAndLateResultsBypassScheduleWithoutReopening() throws {
        for (kind, op) in [("cancel", nil), ("cancel", "sent"), ("accepted", "sent"),
                           ("confirmed_absent", "sent"), ("timeout", "sent"), ("facts", nil)] {
            let eventRef = ["accepted", "confirmed_absent", "timeout"].contains(kind) ? op : nil
            let value = input(kind, state: "done", operation: op, result: eventRef, steps: 0)
            let output = try ProductPort<ResumePolicy> { Product.respond($0) }.call(value, context: context)
            XCTAssertEqual(try assess(value, enabled: false, expires: now, complete: false), .step(output), kind)
            XCTAssertEqual(output.request, "none", kind)
            if kind == "cancel" { XCTAssertEqual(output.state.operationRef, op) }
        }
    }

    func testInterruptedBeforeSendWithIncompleteLedgerIsHeldUntilReadBack() throws {
        let read = input("facts")
        let observed = try ProductPort<ResumePolicy>().call(read, context: context)
        let restart = ResumePolicy.Input(snapshot: observed.state, event: input().event, now: now)
        XCTAssertEqual(try assess(restart, complete: false), .incomplete)
        XCTAssertEqual(try assess(restart, enabled: false, complete: false), .incomplete)
        // Complete evidence that no send started permits observation, not external execution.
        let output = try ProductPort<ResumePolicy> { Product.respond($0) }.call(restart, context: context)
        XCTAssertEqual(output.request, "observe")
        XCTAssertEqual(try assess(restart), .step(output))
    }

    func testInputAndExpiryAreValidatedBeforeAnyIdleOutcome() {
        XCTAssertThrowsError(try assess(input(), enabled: false, expires: "2027-02-29T00:00:00Z"))
        XCTAssertThrowsError(try assess(input("timeout"), enabled: false, complete: false))
        XCTAssertThrowsError(try assess(input("accepted", operation: "sent", result: "other"), enabled: false)) {
            XCTAssertEqual($0 as? ProductFailure, .stale)
        }
        XCTAssertThrowsError(try assess(input(state: "reconciling"), enabled: false))
    }
}
