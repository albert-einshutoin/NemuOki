// Bounded, synthetic checkpoints from the local fault-injection harness.
import Foundation

struct Cut: Decodable {
    struct Step: Decodable {
        let request, response, occurrence: String
    }
    let work, snapshot: String
    let steps: [Step]
    let consumed, pending, delivered: [String]

    var checkpoint: Product.RecoveryCheckpoint {
        (steps.map { (Data($0.request.utf8), Data($0.response.utf8), $0.occurrence) },
         Data(snapshot.utf8), consumed, pending, delivered)
    }
}

struct Pair: Decodable {
    let committed, candidate: Cut
}

while let line = readLine() {
    precondition(line.utf8.count < Product.maxBytes)
    let pair = try JSONDecoder().decode(Pair.self, from: Data(line.utf8))
    precondition(pair.committed.work == "0" && pair.candidate.work == "0")
    let result: String
    do {
        try Product.verifyContinuation(from: pair.committed.checkpoint, to: pair.candidate.checkpoint,
                                       scopeRef: "bench", workId: "0")
        result = "ok"
    } catch let error as Product.ReplayFailure {
        result = "\(error.index) \(error.reason)"
    }
    try FileHandle.standardOutput.write(contentsOf: Data((result + "\n").utf8))
}
