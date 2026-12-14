import Testing
@testable import ObserverCore

@Suite struct TypingSignalTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    @Test func noKeyYetIsNotTyping() {
        #expect(!TypingSignal().isTyping(now: at(0)))
    }

    @Test func typingWithinTheQuietWindow() {
        let typing = TypingSignal()
        typing.keyDown(at: at(1000))
        #expect(typing.isTyping(now: at(1000)))
        #expect(typing.isTyping(now: at(1000 + 6000 - 1)))
    }

    @Test func quietOnceTheWindowHasPassed() {
        let typing = TypingSignal()
        typing.keyDown(at: at(1000))
        #expect(VisualChangeProbe.keyboardQuietWindow == .seconds(6))
        #expect(!typing.isTyping(now: at(1000 + 6000)))
    }

    @Test func theLatestKeyDownCounts() {
        let typing = TypingSignal()
        typing.keyDown(at: at(0))
        typing.keyDown(at: at(5000))
        #expect(typing.isTyping(now: at(10_000)))
        #expect(!typing.isTyping(now: at(11_000)))
    }
}
