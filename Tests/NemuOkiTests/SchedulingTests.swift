import XCTest
@testable import NemuOki

final class SchedulingTests: XCTestCase {
    private let pending = ResumePolicy.State(state: "reconciling", remainingSteps: 2, operationRef: "K")

    private func delay(_ n: Int = 1, state: ResumePolicy.State? = nil, limit: Int = 8,
                       base: Int = 16, cap: Int = 64, minimum: Int = 0,
                       left: Int = 300, sample: Int = 0) throws -> Int? {
        try ResumePolicy.nextReadDelay(for: state ?? pending, operationRef: "K", failedReads: n,
                                       attemptLimit: limit, initialSeconds: base, capSeconds: cap,
                                       minimumSeconds: minimum, remainingSeconds: left, sample: sample)
    }

    func testDelayIsBoundedReproducibleAndRespectsMinimumAndDeadline() throws {
        for (n, upper) in [(1, 16), (2, 32), (3, 64), (7, 64)] {
            let values = try (0..<128).map { try XCTUnwrap(delay(n, sample: $0)) }
            XCTAssertEqual(Set(values), Set((upper / 2)...upper))
        }
        XCTAssertEqual(try delay(minimum: 15, sample: 1), 16)
        XCTAssertEqual(try delay(minimum: 50, sample: 123), 50)
        XCTAssertEqual(try delay(base: 1, cap: 1), 1)
        XCTAssertNil(try delay(minimum: 65))
        XCTAssertNil(try delay(left: 8))
        XCTAssertEqual(try delay(left: 9), 8)
        XCTAssertNil(try delay(8))
        XCTAssertEqual(try delay(2, sample: 15), 31)
    }

    func testExtremeDelaysDoNotWrapOrLoopForAttemptCount() throws {
        XCTAssertEqual(try delay(Int.max - 1, limit: .max, base: 1, cap: .max, left: .max), Int.max / 2)
        XCTAssertNil(try delay(base: .max, cap: .max, minimum: .max, left: .max, sample: .max))
        XCTAssertThrowsError(try delay(0))
        XCTAssertThrowsError(try delay(limit: 0))
        XCTAssertThrowsError(try delay(base: 0))
        XCTAssertThrowsError(try delay(cap: 15))
        XCTAssertThrowsError(try delay(minimum: -1))
        XCTAssertThrowsError(try delay(left: -1))
        XCTAssertThrowsError(try delay(sample: -1))
    }

    func testNoReadForClosedPausedOrUnboundWork() throws {
        for phase in ["done", "paused", "ready", "waiting", "awaiting_result"] {
            XCTAssertNil(try delay(state: .init(state: phase, remainingSteps: 2, operationRef: "K")))
        }
        XCTAssertNil(try delay(state: .init(state: "reconciling", remainingSteps: 0, operationRef: "K")))
        XCTAssertThrowsError(try delay(state: .init(state: "reconciling", remainingSteps: 1))) {
            XCTAssertEqual($0 as? ProductFailure, .invalid)
        }
        XCTAssertThrowsError(try delay(state: .init(state: "reconciling", remainingSteps: 1, operationRef: "new"))) {
            XCTAssertEqual($0 as? ProductFailure, .stale)
        }
    }

    func testClockRollbackAndDistinctInstantsInRepeatedHour() throws {
        let context = ProductContext(requestId: "r", scopeRef: "s", workId: "w", revision: "v")
        for port in [ProductPort<ResumePolicy>(), ProductPort<ResumePolicy> { Product.respond($0) }] {
            for (earlier, due) in [("2026-03-08T06:59:59Z", "2026-03-08T07:00:00Z"),
                                   ("2026-11-01T05:30:00Z", "2026-11-01T06:30:00Z")] {
                let waiting = ResumePolicy.State(state: "waiting", remainingSteps: 2, wakeAt: due)
                let wake = ResumePolicy.Event(id: "once", kind: "wake", consumed: false)
                func call(_ time: String, event: ResumePolicy.Event? = nil) throws -> ResumePolicy.Output {
                    try port.call(.init(snapshot: waiting, event: event ?? wake, now: time), context: context)
                }
                // Committing an early check under the actual firing ID loses the due wake.
                let early = try call(earlier, event: .init(id: "probe", kind: "wake", consumed: false))
                XCTAssertEqual(early, .init(state: waiting, request: "none", reason: "early"))
                XCTAssertEqual(try call(due, event: .init(id: "probe", kind: "wake", consumed: true)).reason,
                               "duplicate")
                let result = try call(due)
                XCTAssertEqual(result.request, "observe")
                XCTAssertEqual(result.state.remainingSteps, 1)
                var consumed = wake
                consumed.consumed = true
                for instant in [earlier, due] {
                    let replay = try port.call(.init(snapshot: result.state, event: consumed, now: instant),
                                               context: context)
                    XCTAssertEqual(replay, .init(state: result.state, request: "none", reason: "duplicate"))
                }
                XCTAssertThrowsError(try call("2026-11-01T01:30:00-05:00"))
                XCTAssertThrowsError(try call("2026-03-08T02:30:00"))
            }
        }
    }
}
