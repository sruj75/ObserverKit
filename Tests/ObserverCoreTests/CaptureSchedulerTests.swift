import Foundation
import Testing
@testable import ObserverCore

@Suite struct CaptureSchedulerTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    /// A scheduler whose last capture attempt ran at `lastCaptureMs`.
    private func scheduler(lastCaptureMs: Int = 0) -> CaptureScheduler {
        var scheduler = CaptureScheduler(now: at(0))
        scheduler.markCaptured(now: at(lastCaptureMs))
        return scheduler
    }

    // MARK: Rate limits

    @Test func rapidClicksGiveAtMostOneCapture() {
        var scheduler = scheduler()
        var captures = 0
        for ms in stride(from: 1000, through: 1150, by: 30) {  // 6 clicks within 150 ms
            if case .capture = scheduler.decide(TriggerRequest(.click), now: at(ms)) {
                captures += 1
                scheduler.markCaptured(now: at(ms))
            }
        }
        #expect(captures == 1)
    }

    @Test func debouncedClickReturnsItsTokens() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let token = UUID()
        #expect(scheduler.decide(TriggerRequest(.click, tokens: [token]), now: at(1199)) == .debounced(tokens: [token]))
        #expect(scheduler.decide(TriggerRequest(.click), now: at(1200)) == .capture(TriggerRequest(.click)))
    }

    @Test func hardCheckpointsBypassTheDebounce() {
        for trigger in CaptureTrigger.allCases where trigger.isHardCheckpoint {
            var scheduler = scheduler(lastCaptureMs: 1000)
            #expect(scheduler.decide(TriggerRequest(trigger), now: at(1050)) == .capture(TriggerRequest(trigger)))
        }
    }

    @Test func typingPauseInsideTheFloorIsDeferredThenPromoted() {
        var scheduler = scheduler(lastCaptureMs: 1000)  // the previous typing-pause frame
        let token = UUID()
        #expect(scheduler.decide(TriggerRequest(.typingPause, tokens: [token]), now: at(1500)) == .deferred(until: at(2500)))
        #expect(scheduler.deferredDueAt == at(2500))
        #expect(scheduler.promoteDeferred(now: at(2499)) == nil)
        #expect(scheduler.promoteDeferred(now: at(2500)) == TriggerRequest(.typingPause, tokens: [token]))
        #expect(scheduler.deferredDueAt == nil)
        #expect(scheduler.promoteDeferred(now: at(3000)) == nil)
    }

    @Test func softFloorCountsFromAnyCapture() {
        var scheduler = scheduler(lastCaptureMs: 1000)  // a click capture
        #expect(scheduler.decide(TriggerRequest(.clipboard), now: at(2000)) == .deferred(until: at(2500)))
        #expect(scheduler.decide(TriggerRequest(.keyPress), now: at(2500)) == .capture(TriggerRequest(.keyPress)))
    }

    @Test func softCheckpointAfterTheFloorCapturesImmediately() {
        for trigger in CaptureTrigger.allCases where trigger.isSoftCheckpoint {
            var scheduler = scheduler(lastCaptureMs: 1000)
            #expect(scheduler.decide(TriggerRequest(trigger), now: at(2500)) == .capture(TriggerRequest(trigger)))
        }
    }

    @Test func latestDeferredKindWinsAndTokensAccumulate() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let a = UUID(), b = UUID()
        _ = scheduler.decide(TriggerRequest(.typingPause, tokens: [a]), now: at(1100))
        _ = scheduler.decide(TriggerRequest(.clipboard, tokens: [b]), now: at(1200))
        #expect(scheduler.promoteDeferred(now: at(2500)) == TriggerRequest(.clipboard, tokens: [a, b]))
    }

    @Test func deferredTokensMergeIntoTheNextCapture() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let held = UUID(), focus = UUID()
        _ = scheduler.decide(TriggerRequest(.clipboard, tokens: [held]), now: at(1100))
        let decision = scheduler.decide(TriggerRequest(.appSwitch, tokens: [focus]), now: at(1150))
        #expect(decision == .capture(TriggerRequest(.appSwitch, tokens: [focus, held])))
        #expect(scheduler.deferredDueAt == nil)
    }

    @Test func debouncedClickDoesNotReleaseTheDeferredCheckpoint() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let held = UUID()
        _ = scheduler.decide(TriggerRequest(.typingPause, tokens: [held]), now: at(1050))
        #expect(scheduler.decide(TriggerRequest(.click), now: at(1100)) == .debounced(tokens: []))
        #expect(scheduler.promoteDeferred(now: at(2500)) == TriggerRequest(.typingPause, tokens: [held]))
    }

    @Test func deferredDueTimeMovesWithTheNextCapture() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        _ = scheduler.decide(TriggerRequest(.typingPause), now: at(1100))
        scheduler.markCaptured(now: at(1200))  // e.g. an idle capture that ran meanwhile
        #expect(scheduler.deferredDueAt == at(2700))
        #expect(scheduler.promoteDeferred(now: at(2500)) == nil)
    }

    @Test func discardDropsTheDeferredCheckpoint() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let held = UUID()
        _ = scheduler.decide(TriggerRequest(.keyPress, tokens: [held]), now: at(1100))
        #expect(scheduler.discardDeferred() == [held])
        #expect(scheduler.deferredDueAt == nil)
        #expect(scheduler.promoteDeferred(now: at(5000)) == nil)
        #expect(scheduler.discardDeferred() == [])
    }

    // MARK: Idle

    /// The spec scenario, run as screenpipe's loop: a pass every 250 ms with nothing drained.
    @Test func readingWithoutInputGivesIdleCaptures() {
        var scheduler = CaptureScheduler(now: at(0))
        var idles = 0
        for ms in stride(from: 0, through: 65_000, by: 250) {
            guard let request = scheduler.pollActivity(now: at(ms)) else { continue }
            if case .capture = scheduler.decide(request, now: at(ms)) {
                idles += 1
                scheduler.markCaptured(now: at(ms))
            }
        }
        #expect(idles == 2)
        #expect(!scheduler.needsIdleCapture(now: at(89_999)))
        #expect(scheduler.needsIdleCapture(now: at(90_000)))
    }

    // MARK: Poll activity (a pass with nothing drained)

    @Test func nothingDueGivesNothing() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        #expect(scheduler.pollActivity(now: at(2000)) == nil)
    }

    @Test func heldCheckpointIsReleasedAfterItsFloor() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        let held = UUID()
        _ = scheduler.decide(TriggerRequest(.typingPause, tokens: [held]), now: at(1100))
        #expect(scheduler.pollActivity(now: at(2499)) == nil)
        #expect(scheduler.pollActivity(now: at(2500)) == TriggerRequest(.typingPause, tokens: [held]))
    }

    /// Screenpipe checks idle before the pending checkpoint; the held tokens join the idle capture.
    @Test func idleComesBeforeTheHeldCheckpoint() {
        var scheduler = scheduler(lastCaptureMs: 0)
        let held = UUID()
        _ = scheduler.decide(TriggerRequest(.clipboard, tokens: [held]), now: at(100))
        let request = scheduler.pollActivity(now: at(30_000))
        #expect(request == TriggerRequest(.idle))
        #expect(scheduler.decide(request!, now: at(30_000)) == .capture(TriggerRequest(.idle, tokens: [held])))
    }

    // MARK: Visual change

    @Test func canCaptureFollowsTheDebounce() {
        let scheduler = scheduler(lastCaptureMs: 1000)
        #expect(!scheduler.canCapture(now: at(1199)))
        #expect(scheduler.canCapture(now: at(1200)))
    }

    @Test func visualChangeIsDebouncedLikeAClick() {
        var scheduler = scheduler(lastCaptureMs: 1000)
        #expect(scheduler.decide(TriggerRequest(.visualChange), now: at(1100)) == .debounced(tokens: []))
        #expect(scheduler.decide(TriggerRequest(.visualChange), now: at(1200)) == .capture(TriggerRequest(.visualChange)))
    }

    /// Screenpipe parity: outside meetings, a video with unchanged window text is deduped.
    @Test func visualChangeWithUnchangedTextIsNotStored() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 42, now: at(1000))
        #expect(!scheduler.shouldStore(hash: 42, trigger: .visualChange, now: at(4000)))
        #expect(scheduler.shouldStore(hash: nil, trigger: .visualChange, now: at(4000)))
        #expect(scheduler.shouldStore(hash: 42, trigger: .visualChange, now: at(31_000)))
    }

    // MARK: Dedup

    @Test func clickWithUnchangedTextIsNotStored() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 42, now: at(1000))
        #expect(!scheduler.shouldStore(hash: 42, trigger: .click, now: at(2000)))
        #expect(scheduler.shouldStore(hash: 43, trigger: .click, now: at(2000)))
    }

    @Test func softCheckpointsAreDeduped() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 42, now: at(1000))
        for trigger in CaptureTrigger.allCases where trigger.isSoftCheckpoint {
            #expect(!scheduler.shouldStore(hash: 42, trigger: trigger, now: at(2000)))
        }
    }

    @Test func hardCheckpointsAreAlwaysStored() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 42, now: at(1000))
        for trigger in CaptureTrigger.allCases where trigger.isHardCheckpoint {
            #expect(scheduler.shouldStore(hash: 42, trigger: trigger, now: at(2000)))
        }
    }

    @Test func appSwitchAwayAndBackIsStoredEachTime() {
        var scheduler = scheduler()
        for ms in [1000, 2000] {
            #expect(scheduler.decide(TriggerRequest(.appSwitch), now: at(ms)) == .capture(TriggerRequest(.appSwitch)))
            scheduler.markCaptured(now: at(ms))
            #expect(scheduler.shouldStore(hash: 42, trigger: .appSwitch, now: at(ms)))
            scheduler.recordStored(hash: 42, now: at(ms))
        }
    }

    @Test func thirtySecondsSinceTheLastStoreForcesAStore() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 42, now: at(1000))
        scheduler.markCaptured(now: at(20_000))  // a deduped attempt does not restart the window
        #expect(!scheduler.shouldStore(hash: 42, trigger: .click, now: at(30_999)))
        #expect(scheduler.shouldStore(hash: 42, trigger: .click, now: at(31_000)))
    }

    @Test func missingOrZeroHashIsNeverDeduped() {
        var scheduler = scheduler()
        scheduler.recordStored(hash: 0, now: at(1000))
        #expect(scheduler.shouldStore(hash: 0, trigger: .click, now: at(2000)))
        scheduler.recordStored(hash: nil, now: at(1000))
        #expect(scheduler.shouldStore(hash: 42, trigger: .click, now: at(2000)))
        scheduler.recordStored(hash: 42, now: at(1000))
        #expect(scheduler.shouldStore(hash: nil, trigger: .click, now: at(2000)))
    }

    @Test func focusChangeResetsTheHash() {
        for trigger in [CaptureTrigger.appSwitch, .windowFocus] {
            var scheduler = scheduler()
            scheduler.recordStored(hash: 42, now: at(1000))
            _ = scheduler.decide(TriggerRequest(trigger), now: at(2000))
            // The focus capture stored nothing (e.g. it failed), so a click on the same text is stored.
            scheduler.markCaptured(now: at(2000))
            #expect(scheduler.shouldStore(hash: 42, trigger: .click, now: at(3000)))
        }
    }
}
