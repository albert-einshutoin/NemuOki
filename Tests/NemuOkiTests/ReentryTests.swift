import XCTest
@testable import NemuOki

final class ReentryTests: XCTestCase {
    typealias Record = (occurrenceID: String, step: String, progress: Bool?)
    private let twice: [Record] = [
        ("a", "review", false), ("b", "fix", false),
        ("c", "review", false), ("d", "fix", false)
    ]

    private func inspect(_ records: [Record], next: String? = "review") throws -> Product.Reentry {
        try Product.assessReentry(history: records, nextStep: next, cycle: ["review", "fix"],
                                  ignoring: ["verify"], threshold: 2)
    }

    func testOnlyConsecutiveCompletedCyclesAboutToRestart() throws {
        XCTAssertEqual(try inspect(twice), .stalled)
        XCTAssertEqual(try inspect(twice, next: nil), .none)
        XCTAssertEqual(try inspect(twice, next: "publish"), .none)
        XCTAssertEqual(try inspect(Array(twice.suffix(2))), .none)
        XCTAssertEqual(try inspect([]), .none)
        var records = twice
        records.insert(("x", "newFacts", false), at: 2)
        XCTAssertEqual(try inspect(records), .none)
        records[2].step = "verify"
        XCTAssertEqual(try inspect(records + [("y", "verify", false)]), .stalled)
    }

    func testIgnorePatternOnlyAndRestrictProgressToCurrentWindow() throws {
        XCTAssertEqual(try inspect([("old", "review", true)] + twice), .stalled)
        XCTAssertEqual(try inspect(twice + [("check", "verify", true)]), .progressing)
        var records = twice
        records[3].progress = nil
        XCTAssertEqual(try inspect(records), .unknown)
        records[0].progress = true
        XCTAssertEqual(try inspect(records), .progressing)
        records.reverse()
        XCTAssertEqual(try inspect(records), .none)
    }

    func testProgressDiagnosisDoesNotSuppressReconciliationOrClaimCompletion() throws {
        let context = ProductContext(requestId: "r", scopeRef: "scope", workId: "work", revision: "v")
        let next = "review"
        let idle = ResumePolicy.Event(id: "wake", kind: "wake", consumed: false)
        let cancel = ResumePolicy.Event(id: "cancel", kind: "cancel", consumed: false)
        var advanced = twice
        advanced[3].progress = true
        var missing = twice
        missing[3].progress = nil
        let cases: [(String, [Record], String?, Product.Reentry, String?, Int, ResumePolicy.Event, String, String)] = [
            ("stalled-pending", twice, next, .stalled, "op", 2, idle, "reconcile", "reconciling"),
            ("progress-pending", advanced, next, .progressing, "op", 2, idle, "reconcile", "reconciling"),
            ("unknown-pending", missing, next, .unknown, "op", 2, idle, "reconcile", "reconciling"),
            ("stalled-no-pending", twice, next, .stalled, nil, 2, idle, "observe", "ready"),
            ("normal-exit", twice, nil, .none, nil, 2, idle, "observe", "ready"),
            ("cancel-pending", twice, next, .stalled, "op", 2, cancel, "none", "done"),
            ("exhausted-pending", twice, next, .stalled, "op", 0, idle, "none", "paused")
        ]
        var naiveFalseStops = 0
        for (name, history, target, verdict, operation, budget, event, request, phase) in cases {
            XCTAssertEqual(try inspect(history, next: target), verdict, name)
            // Baseline: stop every repeated cycle regardless of evidence of progress.
            if target == next && verdict != .stalled { naiveFalseStops += 1 }
            let input = ResumePolicy.Input(
                snapshot: .init(state: "ready", remainingSteps: budget, operationRef: operation),
                event: event, now: "2027-01-01T00:00:00Z")
            for port in [ProductPort<ResumePolicy>(), ProductPort<ResumePolicy> { Product.respond($0) }] {
                let output = try port.call(input, context: context)
                XCTAssertEqual(output.request, request, name)
                XCTAssertEqual(output.state.state, phase, name)
                XCTAssertEqual(output.state.operationRef, operation, name)
                XCTAssertEqual(output.state.remainingSteps, budget - (request == "none" ? 0 : 1), name)
            }
        }
        XCTAssertEqual(naiveFalseStops, 2)
    }

    func testRejectReusedOccurrencesAndMalformedInputEvenOnExit() {
        XCTAssertThrowsError(try inspect(twice + [twice[0]], next: nil)) {
            XCTAssertEqual($0 as? ProductFailure, .stale)
        }
        XCTAssertThrowsError(try inspect([("", "review", false)]))
        XCTAssertThrowsError(try inspect([("id", "bad step", nil)] + twice))
        XCTAssertThrowsError(try inspect(twice, next: ""))
        for (cycle, ignored, threshold) in [([], [], 1), (["a"], ["a"], 1),
                                             ([""], [], 1), (["a"], [""], 1),
                                             (["a"], [], 0), (["a"], [], Int.min)] {
            XCTAssertThrowsError(try Product.assessReentry(history: [], nextStep: nil, cycle: cycle,
                                                           ignoring: ignored, threshold: threshold)) {
                XCTAssertEqual($0 as? ProductFailure, .invalid)
            }
        }
    }

    func testBoundsBeforeMultiplicationOrFiltering() throws {
        var records: [Record] = (0..<10_000).map { ("e\($0)", "a", false) }
        XCTAssertEqual(try Product.assessReentry(history: records, nextStep: "a",
                                                  cycle: ["a"], threshold: 10_000), .stalled)
        records.append(("extra", "a", false))
        XCTAssertThrowsError(try inspect(records, next: nil))
        for n in [5_001, Int.max] {
            XCTAssertThrowsError(try Product.assessReentry(history: [], nextStep: nil,
                                                           cycle: ["a", "b"], threshold: n)) {
                XCTAssertEqual($0 as? ProductFailure, .limit)
            }
        }
        XCTAssertThrowsError(try Product.assessReentry(history: [], nextStep: nil, cycle: ["a"],
                                                       ignoring: Array(repeating: "i", count: 10_001), threshold: 1))
    }

    func testOnlyExactLiveBindingOrReceiptIsPositiveEvidence() throws {
        let live = ("delivery", "s")
        let other = ("other", "t")
        for sessions in [[], [other]] {
            XCTAssertEqual(try Product.assessDelivery(deliveryID: "delivery", acknowledged: false,
                                                       sessions: sessions), .unknown)
        }
        XCTAssertEqual(try Product.assessDelivery(deliveryID: "delivery", acknowledged: false,
                                                  sessions: [other, live, live]), .running(sessionID: "s"))
        XCTAssertEqual(try Product.assessDelivery(deliveryID: "delivery", acknowledged: true,
                                                  sessions: [live]), .acknowledged)
    }

    func testRejectConflictsAndValidateEntireEvidenceEvenWithReceipt() {
        let live = ("d", "s1")
        for ack in [true, false] {
            XCTAssertThrowsError(try Product.assessDelivery(deliveryID: "d", acknowledged: ack,
                                                            sessions: [live, ("d", "s2")])) {
                XCTAssertEqual($0 as? ProductFailure, .denied)
            }
        }
        XCTAssertThrowsError(try Product.assessDelivery(deliveryID: "", acknowledged: true, sessions: []))
        XCTAssertThrowsError(try Product.assessDelivery(deliveryID: "d", acknowledged: true,
                                                        sessions: [live, ("other", "")]))
        XCTAssertThrowsError(try Product.assessDelivery(deliveryID: "d", acknowledged: false,
                                                        sessions: Array(repeating: live, count: 10_001))) {
            XCTAssertEqual($0 as? ProductFailure, .limit)
        }
    }
}
