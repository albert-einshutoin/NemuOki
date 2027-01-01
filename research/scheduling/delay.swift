import Foundation

// All clocks are synthetic. Reuse the same sample for a work item and round across policies.
@main
struct DelayComparison {
    static func main() throws {
        let count = 1_000
        let state = ResumePolicy.State(state: "reconciling", remainingSteps: 7, operationRef: "lookup")
        let cases = [45, 120, 210]
        var seed: UInt64 = 47
        let samples = (0..<(count * 7)).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(seed >> 32)
        }
        for available in cases {
            for policy in ["fixed", "exponential", "full", "half"] {
                var loads = [Int](repeating: 0, count: 300)
                var lag = [Int]()
                for work in 0..<count {
                    var seconds = 0
                    for n in 1...7 {
                        let cap = min(16 << (n - 1), 64)
                        let wait: Int
                        if policy == "fixed" { wait = 32 }
                        else if policy == "exponential" { wait = cap }
                        else if policy == "full" {
                            wait = 1 + samples[work * 7 + n - 1] % cap
                        } else {
                            let sample = samples[work * 7 + n - 1]
                            let lower = cap / 2
                            let delay = try ResumePolicy.nextReadDelay(
                                for: state, operationRef: "lookup", failedReads: n, attemptLimit: 8,
                                initialSeconds: 16, capSeconds: 64, minimumSeconds: 0,
                                remainingSeconds: 300 - seconds, sample: sample)
                            let expected = lower + sample % (cap - lower + 1)
                            precondition(delay == (seconds + expected < 300 ? expected : nil))
                            guard let delay else { break }
                            wait = delay
                        }
                        seconds += wait
                        if seconds >= 300 { break }
                        loads[seconds] += 1
                        if seconds >= available {
                            lag.append(seconds - available)
                            break
                        }
                    }
                }
                lag.sort()
                let result: [String: Any] = [
                    "policy": policy, "available": available, "resolved": lag.count,
                    "peak": loads.max()!, "reads": loads.reduce(0, +),
                    "p95Lag": lag.isEmpty ? -1 : lag[(lag.count * 95 - 1) / 100]
                ]
                print(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            }
        }
    }
}
