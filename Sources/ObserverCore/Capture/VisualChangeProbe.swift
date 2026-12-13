/// Decides when the screen changed without input, so the capture loop can request `.visualChange`.
///
/// Every 3 s, while nothing else is pending, the debounce has passed and no key has gone down for
/// 6 s, the stream's latest frame (or a one-off screenshot when the stream has none) is compared
/// with the reference, and a difference above 0.05 is a visual change. Every capture's frame also
/// becomes the reference (`seed`).
package struct VisualChangeProbe: Sendable {
    package static let checkInterval: Duration = .seconds(3)
    /// No key-down for this long before a check.
    package static let keyboardQuietWindow: Duration = checkInterval * 2
    /// The difference must exceed it.
    package static let threshold = 0.05
    /// How long getting the probe's frame may take before the check is skipped.
    package static let probeTimeout: Duration = .seconds(10)

    private var comparer = FrameComparer()
    private var lastCheckAt: ContinuousClock.Instant

    /// The first check is due one interval after `now`.
    package init(now: ContinuousClock.Instant) {
        lastCheckAt = now
    }

    /// Whether to run a check now. `typing` is `TypingSignal.isTyping`: a key-down within
    /// `keyboardQuietWindow`.
    package func isDue(now: ContinuousClock.Instant, triggerPending: Bool, canCapture: Bool, typing: Bool) -> Bool {
        !triggerPending && canCapture && !typing && now - lastCheckAt >= Self.checkInterval
    }

    /// Runs a check against the probe's frame and returns whether the screen changed. Pass nil when
    /// getting the frame failed or took longer than `probeTimeout`; the check still counts.
    package mutating func check(_ frame: BGRAFrame?, now: ContinuousClock.Instant) -> Bool {
        lastCheckAt = now
        guard let frame else { return false }
        return comparer.compare(frame) > Self.threshold
    }

    /// Makes a captured frame the reference, so the probe doesn't fire for what was just captured.
    package mutating func seed(_ frame: BGRAFrame) {
        _ = comparer.compare(frame)
    }

    /// Forgets the reference, e.g. when the captured display changes.
    package mutating func reset() {
        comparer.reset()
    }
}
