import Testing
@testable import ObserverCore

/// Ports of screenpipe's `liveness_*` tests in `event_driven_capture.rs`.
@Suite struct StreamLivenessWatchTests {
    let t0 = ContinuousClock.now

    /// Feeds `(sequence, ms)` observations to a fresh watch and returns each result.
    private func observe(_ steps: [(UInt64?, Int)]) -> [Bool] {
        var watch = StreamLivenessWatch(now: t0)
        return steps.map { watch.observe(sequence: $0.0, now: t0 + .milliseconds($0.1)) }
    }

    @Test func advancingSequenceNeverRecovers() {
        #expect(!observe((0..<1000).map { (UInt64($0 + 1), $0 * 1000) }).contains(true))
    }

    @Test func missingSequenceNeverRecovers() {
        #expect(!observe((0..<100).map { (nil, $0 * 1000) }).contains(true))
    }

    @Test func recoversWhenFlatPastTheTimeout() {
        #expect(observe([(42, 0), (42, 1000), (42, 3999), (42, 4001)]) == [false, false, false, true])
    }

    @Test func advanceResetsTheStallClock() {
        #expect(observe([(1, 0), (1, 3000), (2, 4000), (2, 5000)]) == [false, false, false, false])
    }

    @Test func sequenceResetAfterRebuildIsHealthy() {
        #expect(observe([(5000, 0), (0, 10_000), (1, 11_000)]) == [false, false, false])
    }

    @Test func cooldownPreventsThrash() {
        let first = 4001
        let results = observe([(7, 0), (7, first), (7, first + 4001), (7, first + 30_000 + 4000 + 1000)])
        #expect(results == [false, true, false, true])
    }
}
