import XCTest
@testable import NemuOki

final class ReplayTests: XCTestCase {
    typealias State = ResumePolicy.State
    typealias Event = ResumePolicy.Event
    typealias Output = ResumePolicy.Output
    typealias Record = Result<Output, ProductFailure>

    private let now = "2026-12-23T06:00:00Z"
    private let start = State(state: "awaiting_result", remainingSteps: 1, operationRef: "K")
    private let timeout = Event(id: "t", kind: "timeout", consumed: false, operationRef: "K")
    private let accepted = Event(id: "a", kind: "accepted", consumed: false, operationRef: "K")
    private let cancel = Event(id: "c", kind: "cancel", consumed: false)

    // Expected records are independent of the kernel under test.
    private func check(_ initial: State, _ steps: [(Event, Record)]) throws {
        for port in [ProductPort<ResumePolicy>(), ProductPort<ResumePolicy> { Product.respond($0) }] {
            var previous = initial
            for (index, pair) in steps.enumerated() {
                let (event, record) = pair
                let context = ProductContext(requestId: "r\(index)", scopeRef: "s", workId: "w", revision: "v\(index)")
                let input = ResumePolicy.Input(snapshot: previous, event: event, now: now)
                let actual: Record
                do { actual = .success(try port.call(input, context: context)) }
                catch let failure as ProductFailure { actual = .failure(failure) }
                XCTAssertEqual(actual, record, "step \(index)")
                let next = try ResumePolicy.verifyRecordedStep(input, after: previous, recorded: record)
                switch actual {
                case .success(let output): XCTAssertEqual(next, output.state)
                case .failure: XCTAssertEqual(next, previous)
                }
                previous = next
            }
        }
    }

    func testUncertainUntilLateConfirmation() throws {
        let pending = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let paused = State(state: "paused", remainingSteps: 0, operationRef: "K")
        let held = State(state: "done", remainingSteps: 0, operationRef: "K")
        let done = State(state: "done", remainingSteps: 0)
        try check(start, [
            (timeout, .success(.init(state: pending, request: "reconcile", reason: "unresolved", requestId: "t/reconcile"))),
            (.init(id: "t", kind: "timeout", consumed: true, operationRef: "K"),
             .success(.init(state: pending, request: "none", reason: "duplicate"))),
            (.init(id: "x", kind: "accepted", consumed: false, operationRef: "other"), .failure(.stale)),
            (.init(id: "w", kind: "wake", consumed: false),
             .success(.init(state: paused, request: "none", reason: "exhausted"))),
            (cancel, .success(.init(state: held, request: "none", reason: "unresolved"))),
            (accepted, .success(.init(state: done, request: "none", reason: "accepted"))),
            (.init(id: "a", kind: "accepted", consumed: true, operationRef: "K"),
             .success(.init(state: done, request: "none", reason: "duplicate")))
        ])
    }

    func testOnlyOneChargeForRedeliveredWakeLeavesNextRoundAvailable() throws {
        let initial = State(state: "reconciling", remainingSteps: 2, operationRef: "K")
        let one = State(state: "reconciling", remainingSteps: 1, operationRef: "K")
        let zero = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let paused = State(state: "paused", remainingSteps: 0, operationRef: "K")
        let wake = Event(id: "w", kind: "wake", consumed: false)
        let resume = Event(id: "r", kind: "resume", consumed: false)
        let first = Output(state: one, request: "reconcile", reason: "unresolved", requestId: "w/reconcile")
        try check(initial, [
            (wake, .success(first)),
            (.init(id: "w", kind: "wake", consumed: true),
             .success(.init(state: one, request: "none", reason: "duplicate"))),
            (resume, .success(.init(state: zero, request: "reconcile", reason: "unresolved", requestId: "r/reconcile")))
        ])
        // An independent wake at the same time is not a duplicate.
        try check(initial, [
            (wake, .success(first)),
            (.init(id: "x", kind: "wake", consumed: false),
             .success(.init(state: zero, request: "reconcile", reason: "unresolved", requestId: "x/reconcile"))),
            (resume, .success(.init(state: paused, request: "none", reason: "exhausted")))
        ])
    }

    func testLateReceiptAfterCancellationRequiresTheOriginalOperation() throws {
        let held = State(state: "done", remainingSteps: 1, operationRef: "K")
        let done = State(state: "done", remainingSteps: 1)
        try check(start, [
            (cancel, .success(.init(state: held, request: "none", reason: "unresolved"))),
            (.init(id: "x", kind: "accepted", consumed: false, operationRef: "other"), .failure(.stale)),
            (.init(id: "w", kind: "wake", consumed: false),
             .success(.init(state: held, request: "none", reason: "unresolved"))),
            (accepted, .success(.init(state: done, request: "none", reason: "accepted")))
        ])
    }

    func testReorderedResultsAndFailedRelease() throws {
        let done = State(state: "done", remainingSteps: 1)
        try check(start, [
            (accepted, .success(.init(state: done, request: "none", reason: "accepted"))),
            (timeout, .failure(.stale)),
            (cancel, .success(.init(state: done, request: "none", reason: "cancelled")))
        ])
        try check(start, [
            (.init(id: "bad", kind: "accepted", consumed: true), .failure(.invalid)),
            (.init(id: String(repeating: "a", count: 249), kind: "confirmed_absent",
                   consumed: false, operationRef: "K"), .failure(.limit)),
            (.init(id: "z", kind: "confirmed_absent", consumed: false, operationRef: "K"),
             .success(.init(state: .init(state: "ready", remainingSteps: 0),
                            request: "observe", reason: "wake", requestId: "z/observe")))
        ])
    }

    private typealias Pair = (request: Data, response: Data)

    private typealias Cause = ResumePolicy.Cause
    private let cause = Cause(scopeRef: "s", causeID: "rpc", episodeID: "first")

    func testCauseRequiresSameScopeCauseAndEpisodeAndCompleteEvidence() throws {
        let rows = [(cause, "w"), (cause, "w")]
        XCTAssertEqual(try ResumePolicy.assessCause(cause, bindings: rows, complete: true), .existing(workId: "w"))
        XCTAssertEqual(try ResumePolicy.assessCause(cause, bindings: rows, complete: false), .unknown)
        XCTAssertEqual(try ResumePolicy.assessCause(cause, bindings: [], complete: false), .unknown)
        for key in [Cause(scopeRef: "other", causeID: "rpc", episodeID: "first"),
                    Cause(scopeRef: "s", causeID: "other", episodeID: "first"),
                    Cause(scopeRef: "s", causeID: "rpc", episodeID: "again")] {
            XCTAssertEqual(try ResumePolicy.assessCause(key, bindings: rows, complete: true), .unseen)
        }
    }

    func testCauseRejectsBothDirectionsOfConflictingAssignment() throws {
        let next = Cause(scopeRef: "s", causeID: "rpc", episodeID: "next")
        for conflict in [(cause, "other"), (next, "w")] {
            for rows in [[(cause, "w"), conflict], [conflict, (cause, "w")]] {
                XCTAssertThrowsError(try ResumePolicy.assessCause(cause, bindings: rows, complete: true)) {
                    XCTAssertEqual($0 as? ProductFailure, .denied)
                }
            }
        }
        let foreign = Cause(scopeRef: "other", causeID: "rpc", episodeID: "next")
        XCTAssertEqual(try ResumePolicy.assessCause(cause, bindings: [(foreign, "w"), (cause, "w")],
                                                     complete: true), .existing(workId: "w"))
    }

    func testCauseValidatesWholeBoundedInput() throws {
        let bad = Cause(scopeRef: "s", causeID: "K", episodeID: "1")
        XCTAssertThrowsError(try ResumePolicy.assessCause(bad, bindings: [], complete: false))
        for row in [(bad, "w"), (cause, ""), (cause, String(repeating: "a", count: 257))] {
            XCTAssertThrowsError(try ResumePolicy.assessCause(cause, bindings: [(cause, "w"), row], complete: false)) {
                XCTAssertEqual($0 as? ProductFailure, .invalid)
            }
        }
        var rows = Array(repeating: (cause, "w"), count: 10_000)
        XCTAssertEqual(try ResumePolicy.assessCause(cause, bindings: rows, complete: true), .existing(workId: "w"))
        rows.append((cause, "w"))
        XCTAssertThrowsError(try ResumePolicy.assessCause(cause, bindings: rows, complete: true)) {
            XCTAssertEqual($0 as? ProductFailure, .limit)
        }
    }

    func testReobservedCauseAfterRestartStillTakesFreshInquiryCancelAndLateResult() throws {
        let initial = State(state: "awaiting_result", remainingSteps: 2, operationRef: "K")
        let one = State(state: "reconciling", remainingSteps: 1, operationRef: "K")
        let zero = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let held = State(state: "done", remainingSteps: 0, operationRef: "K")
        let first = try pair(initial, timeout)
        let saved: Product.RecoveryCheckpoint = (
            [(first.request, first.response, "timeout")], try ProductWire.encode(one),
            ["timeout"], ["t/reconcile"], [])
        let index = [(cause, "w"), (Cause(scopeRef: "s", causeID: "rpc", episodeID: "second"), "new")]
        guard case .existing(let work) = try ResumePolicy.assessCause(cause, bindings: index, complete: true)
        else { return XCTFail("lost work") }
        var current = saved
        func append(_ state: State, _ event: Event, _ occurrence: String) throws {
            let record = try pair(state, event, work: work)
            current.records.append((record.request, record.response, occurrence))
        }
        try append(one, .init(id: "alias", kind: "timeout", consumed: true, operationRef: "K"), "timeout")
        try append(one, .init(id: "new-wake", kind: "wake", consumed: false), "round2")
        try append(zero, cancel, "cancel")
        current.consumed += ["round2", "cancel"]
        current.pending.append("new-wake/reconcile")
        current.snapshot = try ProductWire.encode(held)
        try Product.verifyContinuation(from: saved, to: current, scopeRef: "s", workId: work)
        let cancelled = current
        try append(held, accepted, "receipt")
        current.consumed.append("receipt")
        current.snapshot = try ProductWire.encode(State(state: "done", remainingSteps: 0))
        try Product.verifyContinuation(from: cancelled, to: current, scopeRef: "s", workId: work)
    }

    private func pair(_ state: State, _ event: Event, scope: String = "s",
                      work: String = "w", revision: String = "v") throws -> Pair {
        let value = ResumePolicy.Input(snapshot: state, event: event, now: now)
        let raw = try ProductWire.encode(ProductWire.Request(schema: ResumePolicy.schema,
            requestId: "r", scopeRef: scope, workId: work, revision: revision, input: value))
        return (raw, Product.respond(raw))
    }

    private func rejectReplay(_ records: [Pair], at index: Int, _ reason: String, line: UInt = #line) {
        XCTAssertThrowsError(try Product.verifyReplay(records), line: line) { error in
            XCTAssertEqual((error as? Product.ReplayFailure)?.index, index, line: line)
            XCTAssertEqual((error as? Product.ReplayFailure)?.reason, reason, line: line)
        }
    }

    func testClosedReplayDetectsForgottenConsumptionEvenAcrossOtherEvents() throws {
        let opening = State(state: "awaiting_result", remainingSteps: 3, operationRef: "K")
        let two = State(state: "reconciling", remainingSteps: 2, operationRef: "K")
        let one = State(state: "reconciling", remainingSteps: 1, operationRef: "K")
        let held = State(state: "done", remainingSteps: 1, operationRef: "K")
        let prefix = try [pair(opening, timeout), pair(two, .init(id: "w", kind: "wake", consumed: false))]
        let bad = try pair(one, timeout)
        let extra = try ProductWire.decode(ProductWire.Response<Output>.self, from: bad.response)
        XCTAssertEqual(extra.output?.requestId, "t/reconcile")
        rejectReplay(prefix + [bad], at: 2, "stale")
        let duplicate = Event(id: "t", kind: "timeout", consumed: true, operationRef: "K")
        try Product.verifyReplay(prefix + [pair(one, duplicate), pair(one, cancel), pair(held, accepted)])
        rejectReplay([try pair(one, duplicate)], at: 0, "unavailable")
        rejectReplay(prefix + [try pair(one, .init(id: "t", kind: "wake", consumed: true))], at: 2, "invalid")
        rejectReplay(prefix + [try pair(one, .init(id: "t", kind: "timeout", consumed: true,
                                                  operationRef: "other"))], at: 2, "invalid")
    }

    func testReplayBindsScopeWorkSnapshotAndEachReply() throws {
        let first = try pair(start, timeout)
        let next = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let last = try pair(next, accepted)
        try Product.verifyReplay([first, last])
        rejectReplay([first, try pair(next, accepted, scope: "other")], at: 1, "denied")
        rejectReplay([first, try pair(next, accepted, work: "other")], at: 1, "denied")
        rejectReplay([first, try pair(start, accepted)], at: 1, "stale")
        let changed = try pair(next, accepted, revision: "other")
        rejectReplay([first, (last.request, changed.response)], at: 1, "stale")
        rejectReplay([first, (last.request, first.response)], at: 1, "denied")
        rejectReplay([first, try pair(next, .init(id: "a", kind: "accepted", consumed: false,
                                                   operationRef: "other"))], at: 1, "stale")
        rejectReplay([(Data(#"{"revision":"v","#.utf8) + first.request.dropFirst(), first.response)],
                     at: 0, "invalid")
    }

    func testRecoveryBindsRedeliveriesToHostOccurrences() throws {
        let state = State(state: "reconciling", remainingSteps: 3, operationRef: "K")
        let two = State(state: "reconciling", remainingSteps: 2, operationRef: "K")
        let one = State(state: "reconciling", remainingSteps: 1, operationRef: "K")
        let first = try pair(state, .init(id: "a", kind: "wake", consumed: false))
        let again = try pair(two, .init(id: "b", kind: "wake", consumed: true))
        let extra = try pair(two, .init(id: "b", kind: "wake", consumed: false))
        let next = try pair(two, .init(id: "c", kind: "wake", consumed: false))
        try Product.verifyReplay([first, extra]) // IDs alone cannot identify the repeated firing.
        func check(_ repeated: Pair, key: String = "day14") throws {
            try Product.verifyRecovery([(first.request, first.response, "day14"),
                                        (repeated.request, repeated.response, key),
                                        (next.request, next.response, "day30")],
                scopeRef: "s", workId: "w", snapshot: ProductWire.encode(one),
                consumed: ["day30", "day14"], pending: ["c/reconcile"], delivered: ["a/reconcile"])
        }
        try check(again)
        for (bad, key, reason) in [(extra, "day14", "stale"), (again, "day15", "unavailable"),
                                   (again, "", "invalid"), (again, "K", "invalid"),
                                   (try pair(two, .init(id: "a", kind: "wake", consumed: true)), "other", "invalid"),
                                   (try pair(two, .init(id: "b", kind: "resume", consumed: true)), "day14", "invalid")] {
            XCTAssertThrowsError(try check(bad, key: key)) { error in
                XCTAssertEqual((error as? Product.ReplayFailure)?.index, 1)
                XCTAssertEqual((error as? Product.ReplayFailure)?.reason, reason)
            }
        }
    }

    func testRecoveryRequiresExactCheckpointAndDeliveryPartition() throws {
        let first = try pair(start, timeout)
        let saved = try ProductWire.encode(State(state: "reconciling", remainingSteps: 0, operationRef: "K"))
        let delivery = "t/reconcile"
        func check(_ seen: [String], _ pending: [String], _ sent: [String],
                   _ reason: String, work: String = "w", snapshot: Data? = nil, line: UInt = #line) {
            XCTAssertThrowsError(try Product.verifyRecovery([(first.request, first.response, "timer")],
                scopeRef: "s", workId: work, snapshot: snapshot ?? saved,
                consumed: seen, pending: pending, delivered: sent), line: line) { error in
                XCTAssertEqual((error as? Product.ReplayFailure)?.index, 1, line: line)
                XCTAssertEqual((error as? Product.ReplayFailure)?.reason, reason, line: line)
            }
        }
        check([], [delivery], [], "unavailable")
        check(["timer"], [], [], "unavailable")
        check(["timer"], [delivery], [delivery], "invalid")
        check(["timer", "timer"], [delivery], [], "invalid")
        check(["timer"], ["stray"], [], "invalid")
        check(["timer"], [], [delivery], "denied", work: "another")
        check(["timer"], [], [delivery], "stale", snapshot: try ProductWire.encode(start))
        check(["timer"], [delivery], [], "invalid", snapshot: Data("{}".utf8))
        check(["timer"], Array(repeating: delivery, count: 10_000), [delivery], "limit")
        XCTAssertThrowsError(try Product.verifyRecovery([], scopeRef: "s", workId: "w",
            snapshot: saved, consumed: [], pending: [], delivered: []))
    }

    func testHandoffRejectsChangesThatAreValidInIsolation() throws {
        let previous = State(state: "waiting", remainingSteps: 1, wakeAt: now, operationRef: "K")
        let candidates = [
            State(state: "waiting", remainingSteps: 1, wakeAt: now),
            State(state: "waiting", remainingSteps: 1, wakeAt: now, operationRef: "other"),
            State(state: "ready", remainingSteps: 1, wakeAt: now, operationRef: "K"),
            State(state: "waiting", remainingSteps: 1, operationRef: "K"),
            State(state: "waiting", remainingSteps: 1, wakeAt: "2026-12-23T05:59:59Z", operationRef: "K"),
            State(state: "waiting", remainingSteps: 1, wakeAt: "2026-12-23T06:00:01Z", operationRef: "K"),
            State(state: "waiting", remainingSteps: 2, wakeAt: now, operationRef: "K")
        ]
        let event = Event(id: "resume", kind: "resume", consumed: false)
        let context = ProductContext(requestId: "r", scopeRef: "s", workId: "w", revision: "v")
        for restored in candidates {
            let input = ResumePolicy.Input(snapshot: restored, event: event, now: now)
            // Neither v1 adapter has the earlier device's snapshot.
            for port in [ProductPort<ResumePolicy>(), ProductPort<ResumePolicy> { Product.respond($0) }] {
                let result = try port.call(input, context: context)
                XCTAssertEqual(result.request, restored.operationRef == nil ? "observe" : "reconcile")
                XCTAssertEqual(result.state.operationRef, restored.operationRef)
            }
            XCTAssertThrowsError(try ResumePolicy.validateHandoff(previous: previous, restored: restored)) {
                XCTAssertEqual($0 as? ProductFailure, restored.operationRef == nil ? .invalid : .stale)
            }
        }
    }

    func testHandoffKeepsPendingWorkEvenWhenClosedOrOutOfSteps() throws {
        for phase in ["waiting", "ready", "awaiting_result", "reconciling", "paused", "done"] {
            for wake in [nil, now] {
                let previous = State(state: phase, remainingSteps: 100_000, wakeAt: wake, operationRef: "K")
                try ResumePolicy.validateHandoff(previous: previous, restored: previous)
                var drained = previous
                drained.remainingSteps = 0
                try ResumePolicy.validateHandoff(previous: previous, restored: drained)
                XCTAssertThrowsError(try ResumePolicy.validateHandoff(previous: drained, restored: previous)) {
                    XCTAssertEqual($0 as? ProductFailure, .stale)
                }
            }
        }
        let scheduled = State(state: "awaiting_result", remainingSteps: 1, wakeAt: now, operationRef: "K")
        XCTAssertThrowsError(try ResumePolicy.validateHandoff(previous: start, restored: scheduled))
    }

    func testHandoffValidatesBothStatesBeforeComparing() {
        let idle = State(state: "waiting", remainingSteps: 1)
        for bad in [idle,
                    State(state: "awaiting_result", remainingSteps: 1, operationRef: "K"),
                    State(state: "awaiting_result", remainingSteps: -1, operationRef: "K"),
                    State(state: "awaiting_result", remainingSteps: 100_001, operationRef: "K"),
                    State(state: "unknown", remainingSteps: 1, operationRef: "K"),
                    State(state: "waiting", remainingSteps: 1, wakeAt: "2027-02-29T00:00:00Z", operationRef: "K")] {
            for (previous, restored) in [(bad, start), (start, bad), (bad, bad)] {
                XCTAssertThrowsError(try ResumePolicy.validateHandoff(previous: previous, restored: restored)) {
                    XCTAssertEqual($0 as? ProductFailure, .invalid)
                }
            }
        }
    }

    func testContinuationRejectsIndependentCommitsAndReopenedReceipts() throws {
        let state = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let first = try pair(start, timeout)
        let pending: Product.RecoveryCheckpoint = (
            [(first.request, first.response, "timer")], try ProductWire.encode(state),
            ["timer"], ["t/reconcile"], [])
        var ack = pending
        ack.delivered = ack.pending
        ack.pending = []
        try Product.verifyContinuation(from: pending, to: ack, scopeRef: "s", workId: "w")
        var reformatted = ack
        reformatted.records[0].request = Data([32]) + first.request
        try Product.verifyContinuation(from: ack, to: reformatted, scopeRef: "s", workId: "w")

        let alternate = try pair(start, .init(id: "alt", kind: "timeout", consumed: false, operationRef: "K"))
        var fork = ack
        fork.records = [(alternate.request, alternate.response, "timer")]
        fork.delivered = ["alt/reconcile"]
        var swapped = ack
        swapped.records[0].occurrenceID = "other"
        swapped.consumed = ["other"]
        let revised = try pair(start, timeout, revision: "new")
        var rewritten = ack
        rewritten.records = [(revised.request, revised.response, "timer")]
        for (candidate, index) in [(fork, 0), (swapped, 0), (rewritten, 0), (pending, 1)] {
            try Product.verifyRecovery(candidate.records, scopeRef: "s", workId: "w",
                snapshot: candidate.snapshot, consumed: candidate.consumed, pending: candidate.pending,
                delivered: candidate.delivered)
            XCTAssertThrowsError(try Product.verifyContinuation(from: ack, to: candidate, scopeRef: "s", workId: "w")) {
                XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "stale")
                XCTAssertEqual(($0 as? Product.ReplayFailure)?.index, index)
            }
        }
    }

    func testSameFinalStateDoesNotConcealDifferentPathOrBudgetRefill() throws {
        let two = State(state: "ready", remainingSteps: 2)
        let one = State(state: "ready", remainingSteps: 1)
        let zero = State(state: "ready", remainingSteps: 0)
        let finished = State(state: "done", remainingSteps: 0)
        let a = Event(id: "a", kind: "wake", consumed: false)
        let b = Event(id: "b", kind: "wake", consumed: false)
        let facts = Event(id: "b", kind: "facts", consumed: false)
        let end = Event(id: "c", kind: "cancel", consumed: false)
        let first = try pair(two, a)
        let normal = try pair(one, b)
        let changed = try pair(one, facts)
        let last = try pair(zero, end)
        let consumed = ["a", "b", "c"]
        let delivered = ["a/observe", "b/observe"]
        let snapshot = try ProductWire.encode(finished)
        let good: Product.RecoveryCheckpoint = (
            [(first.request, first.response, "a"), (normal.request, normal.response, "b"),
             (last.request, last.response, "c")], snapshot, consumed, [], delivered)
        var altered = good
        altered.records[1] = (changed.request, changed.response, "b")
        // Both complete checkpoints have the same final state and pass independently.
        for cut in [good, altered] {
            try Product.verifyRecovery(cut.records, scopeRef: "s", workId: "w", snapshot: cut.snapshot,
                                       consumed: cut.consumed, pending: cut.pending, delivered: cut.delivered)
        }
        XCTAssertThrowsError(try Product.verifyContinuation(from: good, to: altered, scopeRef: "s", workId: "w")) {
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "stale")
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.index, 1)
        }
        let refill = try pair(two, b)
        rejectReplay([first, refill], at: 1, "stale")
    }

    func testContinuationVerifiesBothCutsAndRejectsMissingSuffix() throws {
        let first = try pair(start, timeout)
        let state = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let before: Product.RecoveryCheckpoint = (
            [(first.request, first.response, "timer")], try ProductWire.encode(state),
            ["timer"], [], ["t/reconcile"])
        let last = try pair(state, accepted)
        var after = before
        after.records.append((last.request, last.response, "receipt"))
        after.snapshot = try ProductWire.encode(State(state: "done", remainingSteps: 0))
        after.consumed.append("receipt")
        try Product.verifyContinuation(from: before, to: after, scopeRef: "s", workId: "w")
        XCTAssertThrowsError(try Product.verifyContinuation(from: after, to: before, scopeRef: "s", workId: "w")) {
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.index, 1)
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "stale")
        }
        var broken = before
        broken.records[0].response = Data("{}".utf8)
        for (a,b) in [(broken,after), (before,broken)] {
            XCTAssertThrowsError(try Product.verifyContinuation(from: a, to: b, scopeRef: "s", workId: "w")) {
                XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "invalid")
            }
        }
    }

    func testTrustedOrderCatchesReorderedOrMissingIdleEventsWithIdenticalState() throws {
        let closed = State(state: "done", remainingSteps: 0, operationRef: "K")
        func entry(_ id: String, _ consumed: Bool = false) throws -> ResumePolicy.Replay.Record {
            let record = try pair(closed, .init(id: id, kind: "wake", consumed: consumed))
            return (record.request, record.response, consumed ? "first" : id)
        }
        let first = try entry("first"), second = try entry("second"), alias = try entry("alias", true)
        let cut: Product.RecoveryCheckpoint = (
            [first, alias, second], try ProductWire.encode(closed), ["first", "second"], [], [])
        // The snapshot is identical even if the latest consumption and its event both disappear.
        var rollback = cut
        rollback.consumed.removeLast()
        let restored = try ProductWire.decode(State.self, from: rollback.snapshot)
        try ResumePolicy.validateHandoff(previous: closed, restored: restored)
        XCTAssertThrowsError(try Product.verifyContinuation(from: cut, to: rollback, scopeRef: "s", workId: "w")) {
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "unavailable")
        }
        rollback.records.removeLast()
        XCTAssertThrowsError(try Product.verifyContinuation(from: cut, to: rollback, scopeRef: "s", workId: "w")) {
            XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "stale")
        }
        for changed in [[first, second], [first, second, alias], [second, first, alias]] {
            var other = cut
            other.records = changed
            // A self-consistent cut alone cannot witness earlier order or an omitted redelivery.
            try Product.verifyRecovery(changed, scopeRef: "s", workId: "w", snapshot: cut.snapshot,
                                       consumed: cut.consumed, pending: [], delivered: [])
            XCTAssertThrowsError(try Product.verifyContinuation(from: cut, to: other, scopeRef: "s", workId: "w")) {
                XCTAssertEqual(($0 as? Product.ReplayFailure)?.reason, "stale")
            }
        }
    }

    func testClosedReplayBounds() throws {
        rejectReplay([], at: 0, "invalid")
        let first = try pair(start, timeout)
        let pending = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let again = try pair(pending, .init(id: "t", kind: "timeout", consumed: true, operationRef: "K"))
        rejectReplay([first] + Array(repeating: again, count: 10_000), at: 10_000, "limit")
        let padded = again.request + Data(repeating: 32, count: Product.maxBytes - again.request.count)
        rejectReplay([first] + Array(repeating: (padded, again.response), count: 16), at: 16, "limit")
    }

    func testRejectsSplicedSnapshotAndAlteredReceipts() throws {
        let input = ResumePolicy.Input(snapshot: start, event: timeout, now: now)
        let next = State(state: "reconciling", remainingSteps: 0, operationRef: "K")
        let good = Output(state: next, request: "reconcile", reason: "unresolved", requestId: "t/reconcile")
        func reject(_ prior: State, _ result: Record, _ code: ProductFailure, line: UInt = #line) {
            XCTAssertThrowsError(try ResumePolicy.verifyRecordedStep(input, after: prior, recorded: result), line: line) {
                XCTAssertEqual($0 as? ProductFailure, code, line: line)
            }
        }
        // Each record alone is plausible, but the prior step already spent this unit.
        reject(next, .success(good), .stale)
        var prior = start
        prior.remainingSteps = 0
        reject(prior, .success(good), .stale)
        prior = start
        prior.operationRef = "other"
        reject(prior, .success(good), .stale)
        prior = start
        prior.wakeAt = now
        reject(prior, .success(good), .stale)
        var changed = good
        changed.state.operationRef = "other"
        reject(start, .success(changed), .invalid)
        changed.state.operationRef = "K" // Swift considers the Kelvin sign equal to K.
        reject(start, .success(changed), .invalid)
        changed = good
        changed.request = "observe"
        reject(start, .success(changed), .denied)
        reject(start, .failure(.invalid), .invalid)
        let stale = ResumePolicy.Input(snapshot: next, event: .init(id: "a", kind: "accepted",
            consumed: false, operationRef: "wrong"), now: now)
        XCTAssertThrowsError(try ResumePolicy.verifyRecordedStep(stale, after: next, recorded: .failure(.limit))) {
            XCTAssertEqual($0 as? ProductFailure, .invalid)
        }
    }
}
