import Foundation
import Testing
@testable import ObserverCore

@Suite struct CaptureDecisionsTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    private func next(_ loop: inout CaptureDecisions, _ ms: Int, canProbe: Bool = true) -> CaptureDecisions.Step {
        loop.next(now: at(ms), canProbe: canProbe)
    }

    /// Runs a capture to the end with `outcome`, as `CaptureLoop` does.
    @discardableResult
    private func capture(_ loop: inout CaptureDecisions, _ request: TriggerRequest, at ms: Int, outcome: CaptureDecisions.Outcome) -> CaptureDecisions.Finish {
        loop.finish(outcome, tokens: request.tokens, now: at(ms))
    }

    // MARK: Pass order

    @Test func drainedTriggersAreMergedIntoOneCapture() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let copy = UUID(), click = UUID()
        loop.push(TriggerRequest(.clipboard, tokens: [copy]))
        loop.push(TriggerRequest(.click, tokens: [click]))
        // "Copy followed by a click": one clipboard capture linking both.
        #expect(next(&loop, 2000) == .capture(TriggerRequest(.clipboard, tokens: [copy, click])))
        #expect(loop.isQueueEmpty)
    }

    @Test func quietPassAsksIdleBeforeTheVisualCheck() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        #expect(next(&loop, 29_000) == .visualCheck)
        _ = loop.visualCheck(nil, now: at(29_000))
        #expect(next(&loop, 30_000) == .capture(TriggerRequest(.idle)))
    }

    @Test func idleWithAHeldCheckpointLinksTheCopy() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let copy = UUID()
        // A capture at 28.5 s, then a copy 0.2 s later is held by the 1.5 s floor.
        loop.push(TriggerRequest(.appSwitch))
        guard case .capture(let first) = next(&loop, 28_500) else { Issue.record("no capture"); return }
        capture(&loop, first, at: 28_500, outcome: .stored(frameID: 1, contentHash: 7))
        loop.push(TriggerRequest(.clipboard, tokens: [copy]))
        #expect(next(&loop, 28_700) == .none)
        // Idle is due 30 s after the last capture; it takes the held copy's token.
        #expect(next(&loop, 58_500) == .capture(TriggerRequest(.idle, tokens: [copy])))
    }

    @Test func heldCheckpointRunsAfterItsFloor() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let typed = UUID()
        loop.push(TriggerRequest(.windowFocus))
        guard case .capture(let first) = next(&loop, 1000) else { Issue.record("no capture"); return }
        capture(&loop, first, at: 1000, outcome: .stored(frameID: 1, contentHash: nil))
        loop.push(TriggerRequest(.typingPause, tokens: [typed]))
        #expect(next(&loop, 1500) == .none)
        #expect(next(&loop, 2499, canProbe: false) == .none)
        #expect(next(&loop, 2500) == .capture(TriggerRequest(.typingPause, tokens: [typed])))
    }

    // MARK: Visual check

    @Test func visualCheckGate() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        #expect(next(&loop, 2999) == .none)
        #expect(next(&loop, 3000, canProbe: false) == .none)
        #expect(next(&loop, 3000) == .visualCheck)
    }

    @Test func typingHoldsTheVisualCheckBack() {
        let typing = TypingSignal()
        var loop = CaptureDecisions(now: at(0), typing: typing)
        typing.keyDown(at: at(2000))
        #expect(next(&loop, 3000) == .none)  // typed within 6 s
        #expect(next(&loop, 8000) == .visualCheck)
    }

    @Test func visualChangeRequestsACapture() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let black = TestImage.solid(64, 64, 0, 0, 0), white = TestImage.solid(64, 64, 255, 255, 255)
        #expect(next(&loop, 3000) == .visualCheck)
        // The first comparison has no reference and returns 1.
        #expect(loop.visualCheck(black, now: at(3000)) == .capture(TriggerRequest(.visualChange)))
        capture(&loop, TriggerRequest(.visualChange), at: 3000, outcome: .deduped)
        #expect(next(&loop, 6000) == .visualCheck)
        #expect(loop.visualCheck(black, now: at(6000)) == .none)
        #expect(next(&loop, 9000) == .visualCheck)
        #expect(loop.visualCheck(white, now: at(9000)) == .capture(TriggerRequest(.visualChange)))
    }

    @Test func failedProbeFrameStillCounts() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        #expect(next(&loop, 3000) == .visualCheck)
        #expect(loop.visualCheck(nil, now: at(3000)) == .none)
        #expect(next(&loop, 5999) == .none)
        #expect(next(&loop, 6000) == .visualCheck)
    }

    @Test func capturedFrameBecomesTheReference() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let screen = TestImage.textPattern(64, 64, seed: 1)
        _ = loop.screenshotTaken(screen, display: 1, focusedPID: 7, sequence: nil, now: at(100))
        #expect(next(&loop, 3000) == .visualCheck)
        #expect(loop.visualCheck(screen, now: at(3000)) == .none)
    }

    @Test func displayChangeClearsTheReference() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let screen = TestImage.textPattern(64, 64, seed: 1)
        _ = loop.screenshotTaken(screen, display: 1, focusedPID: 7, sequence: nil, now: at(100))
        _ = loop.screenshotTaken(nil, display: 2, focusedPID: 7, sequence: nil, now: at(200))
        #expect(next(&loop, 3000) == .visualCheck)
        #expect(loop.visualCheck(screen, now: at(3000)) == .capture(TriggerRequest(.visualChange)))
    }

    @Test func frozenStreamIsRebuilt() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let rebuilds = [0, 3999, 4000].map { loop.screenshotTaken(nil, display: 1, focusedPID: 7, sequence: 5, now: at($0)) }
        #expect(rebuilds == [false, false, true])
    }

    // MARK: Screenshot plan

    @Test func firstScreenshotSettlesAndTakesFreshPixels() {
        let loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        #expect(loop.screenshotPlan(trigger: .typingPause, focusedPID: 7) == .init(settle: true, fresh: true))
    }

    @Test func sameAppUsesTheStreamUnlessTheTriggerNeedsFreshPixels() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        _ = loop.screenshotTaken(nil, display: 1, focusedPID: 7, sequence: nil, now: at(100))
        #expect(loop.screenshotPlan(trigger: .typingPause, focusedPID: 7) == .init(settle: false, fresh: false))
        #expect(loop.screenshotPlan(trigger: .idle, focusedPID: 7) == .init(settle: false, fresh: false))
        #expect(loop.screenshotPlan(trigger: .click, focusedPID: 7) == .init(settle: false, fresh: true))
        #expect(loop.screenshotPlan(trigger: .appSwitch, focusedPID: 7) == .init(settle: false, fresh: true))
    }

    @Test func appChangeSinceTheLastScreenshotSettles() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        _ = loop.screenshotTaken(nil, display: 1, focusedPID: 7, sequence: nil, now: at(100))
        #expect(loop.screenshotPlan(trigger: .scrollStop, focusedPID: 8) == .init(settle: true, fresh: true))
    }

    // MARK: Finishing attempts

    @Test func everyOutcomeRestartsTheIdleClock() {
        for outcome: CaptureDecisions.Outcome in [.stored(frameID: 1, contentHash: nil), .deduped, .discarded, .failed] {
            var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
            loop.push(TriggerRequest(.manual))
            guard case .capture(let request) = next(&loop, 10_000) else { Issue.record("no capture"); continue }
            capture(&loop, request, at: 10_000, outcome: outcome)
            #expect(next(&loop, 39_999, canProbe: false) == .none, "\(outcome)")
            #expect(next(&loop, 40_000) == .capture(TriggerRequest(.idle)), "\(outcome)")
        }
    }

    @Test func dedupedCaptureLinksToTheLastStoredFrame() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let click = UUID()
        loop.push(TriggerRequest(.appSwitch))
        guard case .capture(let first) = next(&loop, 1000) else { Issue.record("no capture"); return }
        #expect(loop.shouldStore(hash: 42, trigger: .appSwitch, now: at(1000)))
        capture(&loop, first, at: 1000, outcome: .stored(frameID: 7, contentHash: 42))

        loop.push(TriggerRequest(.click, tokens: [click]))
        guard case .capture(let second) = next(&loop, 2000) else { Issue.record("no capture"); return }
        #expect(!loop.shouldStore(hash: 42, trigger: .click, now: at(2000)))
        let finish = capture(&loop, second, at: 2000, outcome: .deduped)
        #expect(finish.link == .link(tokens: [click], frameID: 7))
        #expect(loop.lastStoredFrameID == 7)
    }

    @Test func debouncedClickLinksToTheLastStoredFrame() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let click = UUID()
        loop.push(TriggerRequest(.appSwitch))
        guard case .capture(let first) = next(&loop, 1000) else { Issue.record("no capture"); return }
        capture(&loop, first, at: 1000, outcome: .stored(frameID: 3, contentHash: nil))
        loop.push(TriggerRequest(.click, tokens: [click]))
        #expect(next(&loop, 1100) == .link(tokens: [click], frameID: 3))
    }

    @Test func debouncedClickBeforeAnyFrameIsDropped() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        loop.push(TriggerRequest(.click, tokens: [UUID()]))
        #expect(next(&loop, 100) == .none)
    }

    @Test func pauseDiscardsPendingTriggers() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        loop.push(TriggerRequest(.windowFocus))
        guard case .capture(let first) = next(&loop, 1000) else { Issue.record("no capture"); return }
        capture(&loop, first, at: 1000, outcome: .stored(frameID: 1, contentHash: nil))
        loop.push(TriggerRequest(.typingPause, tokens: [UUID()]))
        #expect(next(&loop, 1200) == .none)  // held by the floor
        loop.push(TriggerRequest(.click))
        loop.discardPending()
        #expect(loop.isQueueEmpty)
        #expect(next(&loop, 2600, canProbe: false) == .none)
    }

    @Test func repeatedFailuresBackOff() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        let backoffs = (1...7).map { loop.finish(.failed, tokens: [], now: at($0 * 1000)).backoff }
        #expect(backoffs == [nil, nil, .seconds(1), .seconds(1), .seconds(1), .seconds(2), .seconds(2)])
        #expect(loop.finish(.stored(frameID: 1, contentHash: nil), tokens: [], now: at(8000)).backoff == nil)
        #expect(loop.finish(.failed, tokens: [], now: at(9000)).backoff == nil)
    }

    @Test func backoffIsCappedAt30Seconds() {
        var loop = CaptureDecisions(now: at(0), typing: TypingSignal())
        var last: Duration?
        for i in 1...200 { last = loop.finish(.failed, tokens: [], now: at(i)).backoff }
        #expect(last == .seconds(30))
    }
}

extension CaptureDecisions {
    mutating func visualCheck(_ image: TestImage, now: ContinuousClock.Instant) -> Step {
        image.withFrame { visualCheck($0, now: now) }
    }

    mutating func screenshotTaken(_ image: TestImage, display: UInt32, focusedPID: Int32?, sequence: UInt64?, now: ContinuousClock.Instant) -> Bool {
        image.withFrame { screenshotTaken($0, display: display, focusedPID: focusedPID, sequence: sequence, now: now) }
    }
}
