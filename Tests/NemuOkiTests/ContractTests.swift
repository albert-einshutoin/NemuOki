import Foundation
import XCTest
@testable import NemuOki

final class ContractTests: XCTestCase {
    private let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testPublicAPI() throws {
        let data = try Data(contentsOf: root.appendingPathComponent("contracts/v1/cases.json"))
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertFalse(cases.isEmpty)
        for (index, sample) in cases.enumerated() {
            let name = try XCTUnwrap(sample["name"] as? String)
            let ids: [String: Any] = [
                "schema": "loop/step/v1", "requestId": name, "scopeRef": "scope", "workId": "work"
            ]
            var request = ids
            request["revision"] = "v1"
            request["input"] = try XCTUnwrap(sample["input"])
            if index == 0 {
                let example = try Data(contentsOf: root.appendingPathComponent("examples/request.jsonl"))
                XCTAssertEqual(try JSONSerialization.jsonObject(with: example) as? NSDictionary,
                               request as NSDictionary)
            }
            var expected = ids
            expected["expectedRevision"] = "v1"
            if let code = sample["error"] as? String {
                expected["error"] = ["code": code, "reason": code]
            } else {
                expected["output"] = try XCTUnwrap(sample["output"])
            }
            let data = try JSONSerialization.data(withJSONObject: request)
            let reply = Product.respond(data)
            XCTAssertEqual(try JSONSerialization.jsonObject(with: reply) as? NSDictionary,
                           expected as NSDictionary, name)

            let port = ProductPort<ResumePolicy> { _ in reply }
            let input = try ProductWire.decode(ProductWire.Request<ResumePolicy.Input>.self, from: data).input
            let context = ProductContext(requestId: name, scopeRef: "scope", workId: "work", revision: "v1")
            if let code = sample["error"] as? String {
                XCTAssertThrowsError(try port.call(input, context: context), name) {
                    XCTAssertEqual(($0 as? ProductFailure)?.rawValue, code, name)
                }
            } else {
                let output = try port.call(input, context: context)
                XCTAssertEqual(try JSONSerialization.jsonObject(with: ProductWire.encode(output)) as? NSDictionary,
                               sample["output"] as? NSDictionary, name)
            }
        }
    }

    func testRejectsSubstitutedTransitions() throws {
        let now = "2026-12-23T06:00:00Z"
        let context = ProductContext(requestId: "r", scopeRef: "scope", workId: "work", revision: "v1")
        func reject(_ input: ResumePolicy.Input, _ output: ResumePolicy.Output, _ code: ProductFailure,
                    line: UInt = #line) throws {
            let reply = try ProductWire.encode(ProductWire.Response(
                schema: ResumePolicy.schema, requestId: context.requestId, scopeRef: context.scopeRef,
                workId: context.workId, expectedRevision: context.revision, output: output, error: nil))
            let port = ProductPort<ResumePolicy> { _ in reply }
            XCTAssertThrowsError(try port.call(input, context: context), line: line) {
                XCTAssertEqual($0 as? ProductFailure, code, line: line)
            }
        }

        var input = ResumePolicy.Input(snapshot: .init(state: "waiting", remainingSteps: 1, wakeAt: now),
                                       event: .init(id: "e", kind: "wake", consumed: false), now: now)
        let observe = ResumePolicy.Output(state: .init(state: "ready", remainingSteps: 0),
                                          request: "observe", reason: "wake", requestId: "e/observe")
        try reject(input, .init(state: input.snapshot, request: "none", reason: "waiting"), .denied)
        var forged = observe
        forged.reason = "refreshed"
        try reject(input, forged, .invalid)
        forged = observe
        forged.state.wakeAt = now
        try reject(input, forged, .invalid)
        forged = observe
        forged.state.remainingSteps = 1
        try reject(input, forged, .invalid)
        forged = observe
        forged.requestId = "other/observe"
        try reject(input, forged, .invalid)
        input.now = "2026-12-23T05:59:59Z"
        try reject(input, observe, .denied)
        try reject(input, .init(state: .init(state: "waiting", remainingSteps: 1),
                                request: "none", reason: "early"), .invalid)

        input.snapshot.operationRef = "op"
        try reject(input, .init(state: input.snapshot, request: "none", reason: "waiting"), .denied)
        try reject(input, .init(state: .init(state: "reconciling", remainingSteps: 0, operationRef: "other"),
                                request: "reconcile", reason: "unresolved", requestId: "e/reconcile"), .invalid)
        input.snapshot.remainingSteps = 0
        try reject(input, .init(state: .init(state: "paused", remainingSteps: 0),
                                request: "none", reason: "exhausted"), .invalid)
        input.snapshot.remainingSteps = 1
        input.event.kind = "cancel"
        try reject(input, .init(state: input.snapshot, request: "none", reason: "unresolved"), .invalid)
        input.event.consumed = true
        try reject(input, .init(state: .init(state: "done", remainingSteps: 1, operationRef: "op"),
                                request: "none", reason: "unresolved"), .invalid)
        input.snapshot.state = "paused"
        input.event = .init(id: "e", kind: "facts", consumed: false)
        try reject(input, .init(state: .init(state: "reconciling", remainingSteps: 0, operationRef: "op"),
                                request: "reconcile", reason: "unresolved", requestId: "e/reconcile"), .denied)
        input.event = .init(id: "e", kind: "accepted", consumed: false, operationRef: "op")
        try reject(input, .init(state: .init(state: "ready", remainingSteps: 1),
                                request: "none", reason: "accepted"), .invalid)
        input.event.kind = "confirmed_absent"
        try reject(input, observe, .denied)
    }

    func testInvalidOperationReferencesNeverReachExchange() {
        let context = ProductContext(requestId: "r", scopeRef: "scope", workId: "work", revision: "v1")
        let port = ProductPort<ResumePolicy> { _ in
            XCTFail("An inconsistent event or snapshot reached the adapter")
            throw ProductFailure.unavailable
        }
        var input = ResumePolicy.Input(snapshot: .init(state: "awaiting_result", remainingSteps: 1),
                                       event: .init(id: "e", kind: "wake", consumed: false),
                                       now: "2026-12-23T06:00:00Z")
        func reject(_ code: ProductFailure, line: UInt = #line) {
            XCTAssertThrowsError(try ResumePolicy.evaluate(input), line: line) {
                XCTAssertEqual($0 as? ProductFailure, code, line: line)
            }
            XCTAssertThrowsError(try port.call(input, context: context), line: line) {
                XCTAssertEqual($0 as? ProductFailure, code, line: line)
            }
        }
        reject(.invalid)
        input.snapshot.operationRef = "op"
        input.event = .init(id: "e", kind: "cancel", consumed: true, operationRef: "op")
        reject(.invalid)
        input.event = .init(id: "e", kind: "confirmed_absent", consumed: false, operationRef: "other")
        reject(.stale)
    }

    func testDeliveryIDLimitOnlyAppliesWhenIssuingARequest() throws {
        let context = ProductContext(requestId: "r", scopeRef: "scope", workId: "work", revision: "v1")
        for port in [ProductPort<ResumePolicy>(), ProductPort<ResumePolicy> { Product.respond($0) }] {
            for (action, ref): (String, String?) in [("observe", nil), ("reconcile", "op")] {
                let id = String(repeating: "a", count: 255 - action.utf8.count)
                var input = ResumePolicy.Input(snapshot: .init(state: "ready", remainingSteps: 1, operationRef: ref),
                                               event: .init(id: id, kind: "resume", consumed: false),
                                               now: "2026-12-23T06:00:00Z")
                XCTAssertEqual(try port.call(input, context: context).requestId, id + "/" + action)
                input.event.id += "a"
                XCTAssertThrowsError(try port.call(input, context: context)) {
                    XCTAssertEqual($0 as? ProductFailure, .limit)
                }
                input.snapshot.remainingSteps = 0
                let paused = try port.call(input, context: context)
                XCTAssertEqual(paused, .init(state: .init(state: "paused", remainingSteps: 0, operationRef: ref),
                                             request: "none", reason: "exhausted"))
            }
        }
    }
}
