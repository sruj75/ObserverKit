/// Decides when the screen changed without input, so the capture loop can request `.visualChange`.
///
/// Port of screenpipe's visual check in `event_driven_capture.rs` (`should_run_visual_check`,
/// `quiet_activity_window_ms`, `visual_change_threshold`), with its default (performance) profile:
/// every 3 s, while nothing else is pending, the debounce has passed and no key has gone down for
/// 6 s, the stream's latest frame (or a one-off screenshot when the stream has none) is compared
/// with the reference, and a difference above 0.05 is a visual change. Every capture's frame also becomes the reference (`seed`), as screenpipe's
/// `capture_can_seed_visual_comparer` allows by default.
public struct VisualChangeProbe: Sendable {
    /// Screenpipe's `visual_check_interval_ms` default.
    public static let checkInterval: Duration = .seconds(3)
    /// No key-down for this long before a check (`quiet_activity_window_ms`: twice the interval).
    public static let keyboardQuietWindow: Duration = checkInterval * 2
    /// Screenpipe's `visual_change_threshold` default. The difference must exceed it.
    public static let threshold = 0.05
    /// How long getting the probe's frame may take before the check is skipped
    /// (screenpipe's `VISUAL_PROBE_TIMEOUT`).
    public static let probeTimeout: Duration = .seconds(10)

    private var comparer = FrameComparer()
    private var lastCheckAt: ContinuousClock.Instant

    /// The first check is due one interval after `now`, as screenpipe's clock starts with its loop.
    public init(now: ContinuousClock.Instant) {
        lastCheckAt = now
    }

    /// Whether to run a check now. `lastKeyDownAt` is nil when no key has gone down yet.
    public func isDue(
        now: ContinuousClock.Instant, triggerPending: Bool, canCapture: Bool,
        lastKeyDownAt: ContinuousClock.Instant?
    ) -> Bool {
        guard !triggerPending, canCapture, now - lastCheckAt >= Self.checkInterval else { return false }
        guard let lastKeyDownAt else { return true }
        return now - lastKeyDownAt >= Self.keyboardQuietWindow
    }

    /// Runs a check against the probe's frame and returns whether the screen changed. Pass nil when
    /// getting the frame failed or took longer than `probeTimeout`; the check still counts, as in screenpipe.
    public mutating func check(_ frame: BGRAFrame?, now: ContinuousClock.Instant) -> Bool {
        lastCheckAt = now
        guard let frame else { return false }
        return comparer.compare(frame) > Self.threshold
    }

    /// Makes a captured frame the reference, so the probe doesn't fire for what was just captured.
    public mutating func seed(_ frame: BGRAFrame) {
        _ = comparer.compare(frame)
    }

    /// Forgets the reference, e.g. when the captured display changes.
    public mutating func reset() {
        comparer.reset()
    }
}
