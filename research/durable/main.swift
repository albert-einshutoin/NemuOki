// Research adapter. Each line is one bounded synthetic SQLite readback.
import Foundation

struct Journal: Decodable {
    struct Step: Decodable {
        let request, response, occurrence: String
    }
    let work, snapshot: String
    let steps: [Step]
    let consumed, pending, delivered: [String]
}

while let line = readLine() {
    let record = try JSONDecoder().decode(Journal.self, from: Data(line.utf8))
    let pairs = record.steps.map { (Data($0.request.utf8), Data($0.response.utf8)) }
    do {
        #if LEGACY
        try Product.verifyReplay(pairs)
        #else
        let steps = zip(pairs, record.steps).map { ($0.0, $0.1, $1.occurrence) }
        try Product.verifyRecovery(steps, scopeRef: "bench", workId: record.work,
            snapshot: Data(record.snapshot.utf8), consumed: record.consumed,
            pending: record.pending, delivered: record.delivered)
        #endif
        print("ok")
    } catch let failure as Product.ReplayFailure {
        print("\(failure.index) \(failure.reason)")
    }
}
