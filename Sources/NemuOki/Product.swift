import Foundation

public enum Product {
    public static let maxBytes = ProductWire.maxBytes

    public enum Reentry: Equatable, Sendable {
        case none, progressing, stalled, unknown
    }

    public enum Delivery: Equatable, Sendable {
        case acknowledged, running(sessionID: String), unknown
    }

    /// Inspect one committed window. Pass nil for a terminal transition or unknown progress.
    /// A stalled pattern is a diagnostic, never a reason to discard a step result.
    public static func assessReentry(
        history: [(occurrenceID: String, step: String, progress: Bool?)],
        nextStep: String?, cycle: [String], ignoring: [String] = [], threshold: Int
    ) throws -> Reentry {
        switch try ResumePolicy.assessReentry(history: history, nextStep: nextStep,
                                              cycle: cycle, ignoring: ignoring, threshold: threshold) {
        case .none: .none
        case .progressing: .progressing
        case .stalled: .stalled
        case .unknown: .unknown
        }
    }

    /// Supply a verified receipt and live bindings scoped to the attempted delivery.
    /// No outcome, including a missing session, authorizes retry.
    public static func assessDelivery(
        deliveryID: String, acknowledged: Bool, sessions: [(deliveryID: String, sessionID: String)]
    ) throws -> Delivery {
        switch try ResumePolicy.assessDelivery(deliveryID: deliveryID, acknowledged: acknowledged, sessions: sessions) {
        case .acknowledged: .acknowledged
        case .running(let id): .running(sessionID: id)
        case .unknown: .unknown
        }
    }

    public struct ReplayFailure: Error {
        public let index: Int
        public let reason: String
    }

    public typealias RecoveryCheckpoint = (
        records: [(request: Data, response: Data, occurrenceID: String)],
        snapshot: Data, consumed: [String], pending: [String], delivered: [String]
    )

    /// Check a self-contained, committed v1 history for one work item.
    /// No requests are dispatched. A host edit or missing prefix requires a new audit.
    public static func verifyReplay(_ records: [(request: Data, response: Data)]) throws {
        guard !records.isEmpty else { throw ReplayFailure(index: 0, reason: "invalid") }
        var replay = ResumePolicy.Replay()
        for (index, record) in records.enumerated() {
            do {
                try replay.append(request: record.request, response: record.response)
            } catch let failure as ProductFailure {
                throw ReplayFailure(index: index, reason: failure.rawValue)
            }
        }
    }

    /// Verify one closed segment against a host checkpoint. Occurrence IDs identify
    /// firings across redelivery. Pending and delivered contain output request IDs.
    /// A checkpoint failure has index records.count. No I/O or automatic repair.
    public static func verifyRecovery(
        _ records: [(request: Data, response: Data, occurrenceID: String)],
        scopeRef: String, workId: String, snapshot: Data,
        consumed: [String], pending: [String], delivered: [String]
    ) throws {
        var replay = ResumePolicy.Replay()
        var index = 0
        do {
            for record in records {
                try replay.append(request: record.request, response: record.response, occurrenceID: record.occurrenceID)
                index += 1
            }
            try replay.verifyCheckpoint(scopeRef: scopeRef, workId: workId, snapshot: snapshot,
                                        consumed: consumed, pending: pending, delivered: delivered)
        } catch let failure as ProductFailure {
            throw ReplayFailure(index: index, reason: failure.rawValue)
        }
    }

    /// Check that a candidate extends a trusted commit in the same closed segment.
    /// This neither grants a lease nor authorizes delivery.
    public static func verifyContinuation(
        from committed: RecoveryCheckpoint, to candidate: RecoveryCheckpoint,
        scopeRef: String, workId: String
    ) throws {
        for cut in [committed, candidate] {
            try verifyRecovery(cut.records, scopeRef: scopeRef, workId: workId, snapshot: cut.snapshot,
                               consumed: cut.consumed, pending: cut.pending, delivered: cut.delivered)
        }
        if let index = try ResumePolicy.Replay.firstConflict(
            committed.records, candidate.records, delivered: committed.delivered, retained: candidate.delivered
        ) {
            throw ReplayFailure(index: index, reason: ProductFailure.stale.rawValue)
        }
    }

    public static func respond(_ request: Data) -> Data {
        do {
            return try ProductWire.respond(ResumePolicy.self, to: request)
        } catch ProductFailure.limit {
            return Data(#"{"transportError":"limit"}"#.utf8)
        } catch {
            return Data(#"{"transportError":"invalid"}"#.utf8)
        }
    }
}
