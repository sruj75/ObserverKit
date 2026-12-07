import Testing
@testable import ObserverCore

@Suite struct ScrollBufferTests {
    let t0 = ContinuousClock.now

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }

    /// A tick over the focused app (pid 100) unless `pid` says otherwise.
    private func tick(
        ms: Int, dx: Int = 0, dy: Int = -1, pid: Int32 = 100, focusedPID: Int32 = 100,
        focused: EventContext = context("Safari"), x: Int = 500, y: Int = 300
    ) -> ScrollTick {
        ScrollTick(
            targetPID: pid, x: x, y: y, deltaX: dx, deltaY: dy,
            focusedPID: focusedPID, focused: focused, stamp: stamp(Int64(ms))
        )
    }

    private func deltaY(_ event: UIEvent?) -> Int? {
        guard case .scroll(_, _, _, let dy)? = event?.kind else { return nil }
        return Int(dy)
    }

    @Test func singleFlickIsOneEventWithSummedDeltas() throws {
        var buffer = ScrollBuffer()
        for i in 0..<30 {
            let ms = i * 10  // 30 ticks within 300 ms
            #expect(buffer.push(tick(ms: ms, dx: i % 2, dy: -3, x: 500 + i, y: 300 + i), now: at(ms)) == nil)
        }
        let lastMs = 290
        #expect(buffer.flushIfDue(now: at(lastMs + 399)) == nil)
        let eventResult = buffer.flushIfDue(now: at(lastMs + 400))
        let event = try #require(eventResult)
        #expect(event.kind == .scroll(x: 500, y: 300, deltaX: 15, deltaY: -90))
        #expect(event.stamp == stamp(0))
        #expect(event.context.appName == "Safari")
        #expect(buffer.flush() == nil)
    }

    /// A tick every 16 ms for 2.5 s, with or without the caller's timer firing in between.
    @Test(arguments: [true, false])
    func longScrollSplitsEverySecond(withTimer: Bool) {
        var buffer = ScrollBuffer()
        var events: [UIEvent] = []
        let tickTimes = Array(stride(from: 0, through: 2_500, by: 16))
        for ms in tickTimes {
            if withTimer, let event = buffer.flushIfDue(now: at(ms)) { events.append(event) }
            if let event = buffer.push(tick(ms: ms), now: at(ms)) { events.append(event) }
        }
        if let event = buffer.flushIfDue(now: at(2_500 + 400)) { events.append(event) }

        #expect(events.count == 3)
        #expect(events.compactMap(deltaY).reduce(0, +) == -tickTimes.count)
    }

    @Test func deadlineIsEarlierOfGapAndMaxBurst() {
        var buffer = ScrollBuffer()
        #expect(buffer.deadline == nil)
        _ = buffer.push(tick(ms: 0), now: at(0))
        #expect(buffer.deadline == at(400))
        _ = buffer.push(tick(ms: 300), now: at(300))
        _ = buffer.push(tick(ms: 650), now: at(650))
        #expect(buffer.deadline == at(1_000))
    }

    /// screenpipe `target_pid_change_splits_bursts`: unattributed ticks over two apps never merge.
    @Test func targetPIDChangeSplits() {
        var buffer = ScrollBuffer()
        _ = buffer.push(tick(ms: 0, dy: -10, pid: 200), now: at(0))
        let first = buffer.push(tick(ms: 50, dy: -7, pid: 300), now: at(50))
        #expect(first?.context == EventContext())
        #expect(deltaY(first) == -10)
        #expect(deltaY(buffer.flush()) == -7)
    }

    @Test(arguments: [context("Finder"), context("Safari", window: "Other tab")])
    func appOrWindowChangeSplits(newFocus: EventContext) throws {
        var buffer = ScrollBuffer()
        _ = buffer.push(tick(ms: 0, dy: -10), now: at(0))
        let firstResult = buffer.push(tick(ms: 50, dy: -7, focused: newFocus), now: at(50))
        let first = try #require(firstResult)
        #expect(first.context == context("Safari"))
        #expect(deltaY(first) == -10)
        let second = buffer.flush()
        #expect(second?.context == newFocus)
        #expect(second?.stamp == stamp(50))
    }

    @Test func backgroundWindowScrollIsUnattributed() {
        // Scrolling another app's window under the cursor: no app name or window title.
        #expect(tick(ms: 0, pid: 200, focusedPID: 100).context == EventContext())
    }

    @Test(arguments: [Int32(100), Int32(0), Int32(-1)])
    func focusedOrUnknownTargetKeepsFocusedContext(pid: Int32) {
        #expect(tick(ms: 0, pid: pid, focusedPID: 100).context == context("Safari"))
    }

    /// screenpipe `saturates_delta_sums_into_i16`.
    @Test func saturatesDeltaSumsIntoInt16() {
        var buffer = ScrollBuffer(gap: .seconds(10), maxBurst: .seconds(3_600))
        for i in 0..<40 {
            _ = buffer.push(tick(ms: i, dx: 2_000, dy: Int(Int16.min)), now: at(i))
        }
        #expect(buffer.flush()?.kind == .scroll(x: 500, y: 300, deltaX: Int16.max, deltaY: Int16.min))
    }

    @Test func gapStartsNewGestureOnNextTick() {
        var buffer = ScrollBuffer()
        _ = buffer.push(tick(ms: 0, dy: -10), now: at(0))
        let first = buffer.push(tick(ms: 400, dy: -3), now: at(400))
        #expect(deltaY(first) == -10)
        #expect(deltaY(buffer.flush()) == -3)
    }

    @Test func zeroMovementTicksAreIgnored() {
        var buffer = ScrollBuffer()
        #expect(buffer.push(tick(ms: 0, dx: 0, dy: 0), now: at(0)) == nil)
        #expect(buffer.deadline == nil)

        // A zero tick does not keep an open gesture alive past its quiet gap.
        _ = buffer.push(tick(ms: 0, dy: -5), now: at(0))
        _ = buffer.push(tick(ms: 300, dx: 0, dy: 0), now: at(300))
        #expect(buffer.deadline == at(400))
    }

    @Test func netZeroGestureIsStillEmitted() {
        var buffer = ScrollBuffer()
        _ = buffer.push(tick(ms: 0, dy: -25), now: at(0))
        _ = buffer.push(tick(ms: 50, dy: 25), now: at(50))
        #expect(buffer.flush()?.kind == .scroll(x: 500, y: 300, deltaX: 0, deltaY: 0))
    }

    @Test func discardDropsOpenGesture() {
        var buffer = ScrollBuffer()
        _ = buffer.push(tick(ms: 0), now: at(0))
        buffer.discard()
        #expect(buffer.deadline == nil)
        #expect(buffer.flushIfDue(now: at(10_000)) == nil)
    }
}
