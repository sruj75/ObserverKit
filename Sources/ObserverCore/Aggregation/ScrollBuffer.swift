/// One raw scroll-wheel tick.
public struct ScrollTick: Sendable, Equatable {
    /// Process that receives the scroll (`kCGEventTargetUnixProcessID`): macOS routes scroll to the
    /// window under the cursor, which may not belong to the focused app. Part of the gesture identity.
    public let targetPID: Int32
    public let x: Int
    public let y: Int
    public let deltaX: Int
    public let deltaY: Int
    public let context: EventContext
    public let stamp: EventStamp

    /// Attributes the tick the way screenpipe does: to the focused app when it is the scroll target
    /// (or the target is unknown), otherwise to no app or window, so a background-window scroll is
    /// stored unattributed rather than mislabeled.
    public init(
        targetPID: Int32, x: Int, y: Int, deltaX: Int, deltaY: Int,
        focusedPID: Int32?, focused: EventContext, stamp: EventStamp
    ) {
        self.targetPID = targetPID
        self.x = x
        self.y = y
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.stamp = stamp
        self.context = targetPID <= 0 || targetPID == focusedPID ? focused : EventContext()
    }
}

/// Aggregates scroll ticks into gestures: a port of screenpipe's `scroll.rs`.
///
/// A gesture ends after `gap` without a tick, after `maxBurst` of continuous scrolling, or when
/// the target pid, app name, or window title changes. The event carries the start position,
/// context and stamp, and the summed deltas clamped to the 16-bit range screenpipe stores; a
/// gesture that scrolls down and back up is kept with 0/0.
///
/// The caller arms a timer for `deadline` and calls `flushIfDue(now:)`.
public struct ScrollBuffer: Sendable {
    public let gap: Duration
    public let maxBurst: Duration

    private struct Burst {
        let first: ScrollTick
        var deltaX: Int
        var deltaY: Int
        let started: ContinuousClock.Instant
        var lastTick: ContinuousClock.Instant
    }

    private var current: Burst?

    public init(gap: Duration = .milliseconds(400), maxBurst: Duration = .seconds(1)) {
        self.gap = gap
        self.maxBurst = maxBurst
    }

    /// When the open gesture ends on its own, or nil if none is open.
    public var deadline: ContinuousClock.Instant? {
        current.map { min($0.lastTick + gap, $0.started + maxBurst) }
    }

    /// Adds a tick. Returns the previous gesture when this tick starts a new one.
    ///
    /// Ticks with no movement are ignored, as screenpipe's tap does: they neither open nor extend a gesture.
    public mutating func push(_ tick: ScrollTick, now: ContinuousClock.Instant) -> UIEvent? {
        guard tick.deltaX != 0 || tick.deltaY != 0 else { return nil }

        var finished: UIEvent?
        if let burst = current, let deadline,
           now >= deadline
            || burst.first.targetPID != tick.targetPID
            || burst.first.context != tick.context {
            finished = flush()
        }

        var burst = current ?? Burst(first: tick, deltaX: 0, deltaY: 0, started: now, lastTick: now)
        burst.deltaX += tick.deltaX
        burst.deltaY += tick.deltaY
        burst.lastTick = now
        current = burst
        return finished
    }

    /// Flushes the gesture if `deadline` has passed.
    public mutating func flushIfDue(now: ContinuousClock.Instant) -> UIEvent? {
        guard let deadline, now >= deadline else { return nil }
        return flush()
    }

    /// Ends the gesture now. Returns nil if none is open.
    public mutating func flush() -> UIEvent? {
        guard let burst = current else { return nil }
        current = nil
        let first = burst.first
        return UIEvent(
            stamp: first.stamp,
            context: first.context,
            kind: .scroll(x: first.x, y: first.y, deltaX: Int16(clamping: burst.deltaX), deltaY: Int16(clamping: burst.deltaY))
        )
    }

    /// Drops the open gesture without emitting it.
    public mutating func discard() {
        current = nil
    }
}
