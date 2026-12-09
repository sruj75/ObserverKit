import Foundation
import Testing
@testable import ObserverCore

@Suite struct VisualChangeProbeTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    private func isDue(
        _ probe: VisualChangeProbe, nowMs: Int = 4000, triggerPending: Bool = false, canCapture: Bool = true,
        lastKeyDownMs: Int? = nil
    ) -> Bool {
        probe.isDue(now: at(nowMs), triggerPending: triggerPending, canCapture: canCapture, lastKeyDownAt: lastKeyDownMs.map(at))
    }

    // MARK: Gate (ports of screenpipe's `visual_check_*` tests)

    @Test func skipsWhileKeyboardActivityIsRecent() {
        let probe = VisualChangeProbe(now: at(0))
        #expect(!isDue(probe, nowMs: 10_000, lastKeyDownMs: 10_000 - 6000 + 1))
    }

    @Test func runsAfterKeyboardActivityIsQuiet() {
        let probe = VisualChangeProbe(now: at(0))
        #expect(isDue(probe, nowMs: 10_000, lastKeyDownMs: 10_000 - 6000))
    }

    @Test func keepsTheExistingTriggerGate() {
        let probe = VisualChangeProbe(now: at(0))
        #expect(!isDue(probe, triggerPending: true))
    }

    // MARK: Gate (ours)

    @Test func noKeyYetCountsAsQuiet() {
        #expect(isDue(VisualChangeProbe(now: at(0)), lastKeyDownMs: nil))
    }

    @Test func waitsForTheDebounce() {
        #expect(!isDue(VisualChangeProbe(now: at(0)), canCapture: false))
    }

    @Test func runsEveryThreeSeconds() {
        var probe = VisualChangeProbe(now: at(0))
        #expect(!isDue(probe, nowMs: 2999))
        #expect(isDue(probe, nowMs: 3000))
        _ = probe.check(nil, now: at(3000))
        #expect(!isDue(probe, nowMs: 5999))
        #expect(isDue(probe, nowMs: 6000))
    }

    // MARK: Check

    @Test func firstFrameCountsAsAChange() {
        var probe = VisualChangeProbe(now: at(0))
        let changed = TestImage.solid(64, 64, 0, 0, 0).withFrame { probe.check($0, now: at(3000)) }
        #expect(changed)
    }

    @Test func unchangedScreenIsNoChange() {
        var probe = VisualChangeProbe(now: at(0))
        let image = TestImage.solid(64, 64, 0, 0, 0)
        _ = image.withFrame { probe.check($0, now: at(3000)) }
        let changed = image.withFrame { probe.check($0, now: at(6000)) }
        #expect(!changed)
    }

    @Test func largeChangeIsAChange() {
        var probe = VisualChangeProbe(now: at(0))
        _ = TestImage.solid(64, 64, 0, 0, 0).withFrame { probe.check($0, now: at(3000)) }
        let changed = TestImage.solid(64, 64, 255, 255, 255).withFrame { probe.check($0, now: at(6000)) }
        #expect(changed)
    }

    @Test func seededCaptureIsTheReference() {
        var probe = VisualChangeProbe(now: at(0))
        _ = TestImage.solid(64, 64, 0, 0, 0).withFrame { probe.check($0, now: at(3000)) }
        let white = TestImage.solid(64, 64, 255, 255, 255)
        white.withFrame { probe.seed($0) }
        let changed = white.withFrame { probe.check($0, now: at(6000)) }
        #expect(!changed)
    }

    @Test func missingFrameStillCountsAsACheck() {
        var probe = VisualChangeProbe(now: at(0))
        let changed = probe.check(nil, now: at(3000))
        #expect(!changed)
        #expect(!isDue(probe, nowMs: 4000))
    }

    @Test func resetForgetsTheReference() {
        var probe = VisualChangeProbe(now: at(0))
        let image = TestImage.solid(64, 64, 0, 0, 0)
        _ = image.withFrame { probe.check($0, now: at(3000)) }
        probe.reset()
        let changed = image.withFrame { probe.check($0, now: at(6000)) }
        #expect(changed)
    }
}
