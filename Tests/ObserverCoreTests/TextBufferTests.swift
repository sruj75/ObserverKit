import Testing
@testable import ObserverCore

@Suite struct TextBufferTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    private func chars(_ s: String) -> [TypedKey] { s.map { .text(String($0)) } }

    /// Types `keys` 50 ms apart starting at `startMs`; returns the events the pushes emitted.
    @discardableResult
    private func type(
        _ keys: [TypedKey], into buffer: inout TextBuffer, context ctx: EventContext, startMs: Int
    ) -> [UIEvent] {
        keys.enumerated().compactMap { i, key in
            let ms = startMs + i * 50
            return buffer.push(key, context: ctx, stamp: stamp(Int64(ms)), now: at(ms))
        }
    }

    @Test func backspaceCorrectsTypo() throws {
        var buffer = TextBuffer()
        let keys = chars("helo") + [.backspace] + chars("lo")
        #expect(type(keys, into: &buffer, context: context(), startMs: 0).isEmpty)

        let lastKeyMs = (keys.count - 1) * 50
        #expect(buffer.flushIfDue(now: at(lastKeyMs + 299)) == nil)
        let eventResult = buffer.flushIfDue(now: at(lastKeyMs + 300))
        let event = try #require(eventResult)
        #expect(event.kind == .text("hello"))
        #expect(event.textLength == 5)
        #expect(event.stamp == stamp(0))
        #expect(buffer.flush() == nil)
    }

    @Test func windowChangeSplitsBurstKeepingStartAttribution() throws {
        var buffer = TextBuffer()
        #expect(type(chars("abc"), into: &buffer, context: context(window: "A"), startMs: 0).isEmpty)

        let split = type(chars("def"), into: &buffer, context: context(window: "B"), startMs: 150)
        #expect(split.count == 1)
        #expect(split.first?.kind == .text("abc"))
        #expect(split.first?.context.windowTitle == "A")
        #expect(split.first?.stamp == stamp(0))

        let secondResult = buffer.flushIfDue(now: at(250 + 300))
        let second = try #require(secondResult)
        #expect(second.kind == .text("def"))
        #expect(second.context.windowTitle == "B")
        #expect(second.stamp == stamp(150))
    }

    @Test func appChangeSplitsBurst() {
        var buffer = TextBuffer()
        type(chars("ab"), into: &buffer, context: context("Notes", pid: 1), startMs: 0)
        let split = type(chars("c"), into: &buffer, context: context("Mail", pid: 2), startMs: 100)
        #expect(split.map(\.kind) == [.text("ab")])
        #expect(split.first?.context.appName == "Notes")
    }

    @Test func urlChangeAloneDoesNotSplit() {
        var buffer = TextBuffer()
        var ctx = context("Safari", window: "Page")
        ctx.browserURL = "https://a.example"
        type(chars("ab"), into: &buffer, context: ctx, startMs: 0)
        ctx.browserURL = "https://b.example"
        #expect(type(chars("c"), into: &buffer, context: ctx, startMs: 100).isEmpty)
        #expect(buffer.flush()?.kind == .text("abc"))
    }

    @Test func deadlineTracksLastKeystroke() {
        var buffer = TextBuffer()
        #expect(buffer.deadline == nil)
        _ = buffer.push(.text("a"), context: context(), stamp: stamp(0), now: at(0))
        #expect(buffer.deadline == at(300))
        _ = buffer.push(.text("b"), context: context(), stamp: stamp(200), now: at(200))
        #expect(buffer.deadline == at(500))
        #expect(buffer.flushIfDue(now: at(400)) == nil)
        #expect(buffer.flushIfDue(now: at(500))?.kind == .text("ab"))
        #expect(buffer.deadline == nil)
    }

    @Test func emptyBurstsEmitNothing() {
        var buffer = TextBuffer()
        _ = buffer.push(.backspace, context: context(), stamp: stamp(0), now: at(0))
        #expect(buffer.deadline == nil)
        #expect(buffer.flush() == nil)

        type(chars("ab") + [.backspace, .backspace], into: &buffer, context: context(), startMs: 0)
        #expect(buffer.flushIfDue(now: at(10_000)) == nil)
    }

    @Test func erasedBurstRestartsWithNewAttribution() {
        var buffer = TextBuffer()
        type(chars("a") + [.backspace], into: &buffer, context: context(window: "A"), startMs: 0)
        type(chars("b"), into: &buffer, context: context(window: "B"), startMs: 100)
        let event = buffer.flush()
        #expect(event?.kind == .text("b"))
        #expect(event?.context.windowTitle == "B")
        #expect(event?.stamp == stamp(100))
    }

    @Test func lateTimerStillSplitsIdleBurst() {
        // The Recorder's timer can fire after the next keystroke; the burst must still end at 300 ms idle.
        var buffer = TextBuffer()
        type(chars("ab"), into: &buffer, context: context(), startMs: 0)
        let finished = buffer.push(.text("c"), context: context(), stamp: stamp(400), now: at(400))
        #expect(finished?.kind == .text("ab"))
        #expect(finished?.stamp == stamp(0))
        let next = buffer.flush()
        #expect(next?.kind == .text("c"))
        #expect(next?.stamp == stamp(400))
    }

    @Test func keystrokeJustBeforeDeadlineExtendsBurst() {
        var buffer = TextBuffer()
        _ = buffer.push(.text("a"), context: context(), stamp: stamp(0), now: at(0))
        #expect(buffer.push(.text("b"), context: context(), stamp: stamp(299), now: at(299)) == nil)
        #expect(buffer.flush()?.kind == .text("ab"))
    }

    @Test func backspaceRemovesOneScalarLikeScreenpipe() {
        // Screenpipe pops one Rust `char` (Unicode scalar), not a grapheme cluster.
        var buffer = TextBuffer()
        type([.text("e"), .text("\u{301}"), .backspace], into: &buffer, context: context(), startMs: 0)
        let event = buffer.flush()
        #expect(event?.kind == .text("e"))
        #expect(event?.textLength == 1)
    }

    @Test func discardDropsPendingText() {
        var buffer = TextBuffer()
        type(chars("secret"), into: &buffer, context: context(), startMs: 0)
        buffer.discard()
        #expect(buffer.deadline == nil)
        #expect(buffer.flushIfDue(now: at(10_000)) == nil)
    }
}
