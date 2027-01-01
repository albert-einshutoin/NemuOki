import XCTest
@testable import NemuOki

final class ReminderTests: XCTestCase {
    private let start = "2027-01-01T00:00:00Z"
    private let early = "2027-01-01T00:00:10Z"
    private let due = "2027-01-01T00:01:00Z"
    private let later = "2027-01-01T00:02:00Z"

    private func probe(_ now: String, _ reason: ResumePolicy.WaitReason = .decision,
                       deadline: String? = nil, activity: String? = nil, last: String? = nil,
                       attempts: Int = 0, limit: Int = 2, quiet: Int = 60,
                       phase: String = "waiting", steps: Int = 2, operation: String? = nil,
                       event: ResumePolicy.Event = .init(id: "wake", kind: "wake", consumed: false)
    ) throws -> ResumePolicy.Reminder {
        let state = ResumePolicy.State(state: phase, remainingSteps: steps, operationRef: operation)
        return try ResumePolicy.assessReminder(
            .init(snapshot: state, event: event, now: now), reason: reason,
            due: deadline, lastActivity: activity ?? start, lastReminder: last,
            attempts: attempts, limit: limit, quietSeconds: quiet)
    }

    func testDeadlineCanAdvanceOnlyTheFirstReminder() throws {
        XCTAssertEqual(try probe(start, deadline: early), .wait(seconds: 10))
        XCTAssertEqual(try probe(early), .wait(seconds: 50))
        XCTAssertEqual(try probe(early, .approval, deadline: early), .remind(attempt: 1))
        XCTAssertEqual(try probe(due, deadline: later), .remind(attempt: 1))
        XCTAssertEqual(try probe(due, deadline: early, last: early, attempts: 1), .wait(seconds: 10))
        XCTAssertEqual(try probe(later, activity: due, last: early, attempts: 1), .remind(attempt: 2))
        XCTAssertEqual(try probe(later, activity: later, last: early, attempts: 1), .wait(seconds: 60))
    }

    func testRepeatedWakesDoNotRefillAnEpisode() throws {
        var attempts = 0
        var last: String?
        for time in [due, later] {
            // Concurrent readers propose the same logical attempt. Only the host can commit it.
            for id in 1...32 {
                let event = ResumePolicy.Event(id: String(id) + time, kind: "resume", consumed: false)
                XCTAssertEqual(try probe(time, last: last, attempts: attempts, event: event),
                               .remind(attempt: attempts + 1))
            }
            attempts += 1
            last = time
            let saved = try probe(time, deadline: early, last: last, attempts: attempts)
            XCTAssertEqual(saved, attempts == 1 ? .wait(seconds: 60) : .stopped)
            let alias = ResumePolicy.Event(id: "redelivery" + time, kind: "resume", consumed: true)
            XCTAssertEqual(try probe(time, last: last, attempts: attempts, event: alias),
                           .step(.init(state: .init(state: "waiting", remainingSteps: 2),
                                       request: "none", reason: "duplicate")))
        }
        XCTAssertEqual(try probe("2028-01-01T00:00:00Z", activity: later, last: last, attempts: 2), .stopped)
        XCTAssertEqual(try probe(later, last: due, attempts: 1, limit: 0), .stopped)
        XCTAssertEqual(try probe(later, activity: due), .remind(attempt: 1)) // New host-confirmed episode.
    }

    func testWaitReasonAndStateCannotCreateAuthority() throws {
        XCTAssertEqual(try probe(due, .external), .stopped)
        XCTAssertEqual(try probe(due, .invalidated), .reevaluate)
        for phase in ["paused", "done", "ready"] {
            XCTAssertEqual(try probe(due, .approval, phase: phase), .stopped)
        }
        XCTAssertEqual(try probe(due, steps: 0), .stopped)
        XCTAssertEqual(try probe(due, limit: 0), .stopped)
        let ordinary = ResumePolicy.Input(
            snapshot: .init(state: "waiting", remainingSteps: 1, wakeAt: due),
            event: .init(id: "job", kind: "wake", consumed: false), now: due)
        var reminder = ordinary
        reminder.event.id = "reminder"
        XCTAssertEqual(try ResumePolicy.assessReminder(
            reminder, reason: .external, due: nil, lastActivity: start, lastReminder: nil,
            attempts: 0, limit: 2, quietSeconds: 60), .stopped)
        XCTAssertEqual(try ResumePolicy.evaluate(ordinary).request, "observe")
    }

    func testPriorityMatchesTheWholeV1Step() throws {
        let context = ProductContext(requestId: "req", scopeRef: "s", workId: "w", revision: "v")
        let port = ProductPort<ResumePolicy> { Product.respond($0) }
        for (kind, op, consumed) in [("wake", "K", false), ("wake", nil, true), ("facts", nil, false),
                                      ("facts", "K", false), ("cancel", "K", false), ("cancel", nil, false),
                                      ("timeout", "K", false), ("accepted", "K", false),
                                      ("confirmed_absent", "K", false)] {
            let result = ["accepted", "confirmed_absent", "timeout"].contains(kind)
            let event = ResumePolicy.Event(id: kind, kind: kind, consumed: consumed, operationRef: result ? op : nil)
            for steps in [0, 2] {
                let state = ResumePolicy.State(state: "waiting", remainingSteps: steps, operationRef: op)
                let output = try port.call(.init(snapshot: state, event: event, now: due), context: context)
                XCTAssertEqual(try probe(due, .invalidated, limit: 0, steps: steps, operation: op, event: event),
                               .step(output), kind)
            }
        }
        XCTAssertThrowsError(try probe(due, operation: "K", event:
            .init(id: "a", kind: "accepted", consumed: false, operationRef: "other"))) {
            XCTAssertEqual($0 as? ProductFailure, .stale)
        }
    }

    func testRejectsClockRollbackAndInconsistentOrUnboundedCounters() {
        XCTAssertThrowsError(try probe(start, activity: due)) { XCTAssertEqual($0 as? ProductFailure, .stale) }
        XCTAssertThrowsError(try probe(start, last: due, attempts: 1))
        XCTAssertThrowsError(try probe(due, deadline: "2027-02-29T00:00:00Z"))
        XCTAssertThrowsError(try probe(due, last: "bad", attempts: 1))
        XCTAssertThrowsError(try probe(due, last: start))
        XCTAssertThrowsError(try probe(due, attempts: 1))
        XCTAssertThrowsError(try probe(due, attempts: -1))
        XCTAssertThrowsError(try probe(due, limit: -1))
        XCTAssertThrowsError(try probe(due, quiet: 0))
        XCTAssertThrowsError(try probe(due, limit: 10_001)) { XCTAssertEqual($0 as? ProductFailure, .limit) }
        XCTAssertThrowsError(try probe(due, last: start, attempts: .max))
        XCTAssertThrowsError(try probe(due, phase: "awaiting_result"))
    }

    func testRestoredReminderRecordKeepsReadSeparateFromResolution() throws {
        struct Record: Codable {
            var attempts: Int
            var last: String?
            var seen: Bool
            var resolved: Bool
        }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("nemuoki-reminder-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        func save(_ record: Record) throws {
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
        }
        func load() throws -> Record {
            try JSONDecoder().decode(Record.self, from: Data(contentsOf: url))
        }
        func decide(_ record: Record, _ time: String, consumed: Bool = false) throws -> ResumePolicy.Reminder {
            let event = ResumePolicy.Event(id: "firing", kind: "wake", consumed: consumed)
            return try probe(time, .approval, deadline: early, last: record.last, attempts: record.attempts,
                             phase: record.resolved ? "done" : "waiting", event: event)
        }

        try save(Record(attempts: 0, last: nil, seen: false, resolved: false))
        XCTAssertEqual(try decide(load(), start), .wait(seconds: 10))
        XCTAssertEqual(try decide(load(), early), .remind(attempt: 1))
        try save(Record(attempts: 1, last: early, seen: true, resolved: false))
        for id in 0..<32 {
            let restored = try load()
            XCTAssertTrue(restored.seen, "\(id)")
            XCTAssertFalse(restored.resolved, "\(id)")
            XCTAssertEqual(try decide(restored, due), .wait(seconds: 10), "\(id)")
        }
        XCTAssertEqual(try decide(load(), early, consumed: true),
                       .step(.init(state: .init(state: "waiting", remainingSteps: 2),
                                   request: "none", reason: "duplicate")))
        XCTAssertEqual(try decide(load(), "2027-01-01T00:01:10Z"), .remind(attempt: 2))
        try save(Record(attempts: 2, last: "2027-01-01T00:01:10Z", seen: true, resolved: false))
        XCTAssertEqual(try decide(load(), "2028-01-01T00:00:00Z"), .stopped)
        try save(Record(attempts: 2, last: "2027-01-01T00:01:10Z", seen: true, resolved: true))
        XCTAssertEqual(try decide(load(), "2028-01-01T00:00:00Z"), .stopped)
    }
}
