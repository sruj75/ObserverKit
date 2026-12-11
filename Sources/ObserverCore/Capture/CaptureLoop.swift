import Foundation

/// The capture loop's decisions: a port of the state screenpipe's `event_driven_capture_loop` keeps
/// across passes, in one place, so the I/O side only runs what it is told.
///
/// It owns the trigger buffer, the `CaptureScheduler`, the `VisualChangeProbe` and the
/// `StreamLivenessWatch`. The engine runs one pass per tick:
/// 1. If `isQueueEmpty`, sleep `CaptureScheduler.pollInterval`. While recording is off, call
///    `discardPending()` instead of a pass.
/// 2. `next(now:lastKeyDownAt:canProbe:)` drains the buffer, else asks `pollActivity` (idle, then
///    the held soft checkpoint), else runs the visual-check gate, and decides the request:
///    - `.capture`: capture, asking `screenshotPlan` before it, `shouldStore` once the window text
///      is hashed, and calling `screenshotTaken` after a screenshot. Then `finish` with the
///      outcome, **always**.
///    - `.visualCheck`: get the probe's frame (within `VisualChangeProbe.probeTimeout`) and hand it
///      to `visualCheck`, which returns the next step.
///    - `.link`: link the events to the already stored frame (debounced capture).
///    - `.none`: nothing to do this pass.
///
/// `finish` restarts the debounce, checkpoint and idle clocks for every attempt (stored, deduped,
/// discarded or failed), as screenpipe's `mark_captured` does on each of its result branches.
public struct CaptureLoop: Sendable {
    /// Screenpipe's macOS `CAPTURE_OPERATION_TIMEOUT`: a whole capture past this is abandoned and
    /// counts as failed.
    public static let operationTimeout: Duration = .seconds(20)
    /// After this many consecutive failures the loop backs off (screenpipe's capture error backoff).
    public static let backoffAfterErrors = 3
    public static let maxBackoff: Duration = .seconds(30)

    public enum Step: Sendable, Equatable {
        case none
        case capture(TriggerRequest)
        /// Link these events to the stored frame `frameID`: the screen is unchanged since it.
        case link(tokens: [UUID], frameID: Int64)
        case visualCheck
    }

    /// How a capture attempt ended.
    public enum Outcome: Sendable, Equatable {
        /// A frame row was written.
        case stored(frameID: Int64, contentHash: Int64?)
        /// Skipped because its content hash equals the last stored frame's.
        case deduped
        /// Refused by the recording or privacy gate; nothing written.
        case discarded
        /// An error or the operation timeout.
        case failed
    }

    /// How a capture takes its screenshot.
    public struct ScreenshotPlan: Sendable, Equatable {
        /// Wait `CaptureScheduler.contextCaptureSettle` first, so the new app can draw.
        public var settle: Bool
        /// A one-off screenshot rather than the stream's latest frame.
        public var fresh: Bool
    }

    public struct Finish: Sendable, Equatable {
        /// Events to link to an earlier stored frame (screenpipe links a capture that skipped its
        /// DB write to `last_frame_id`).
        public var link: Step?
        /// How long to wait before the next pass after repeated failures.
        public var backoff: Duration?
    }

    private var queue = TriggerQueue()
    private var scheduler: CaptureScheduler
    private var probe: VisualChangeProbe
    private var liveness: StreamLivenessWatch
    /// The last stored frame, for linking debounced and deduped captures.
    public private(set) var lastStoredFrameID: Int64?
    private var lastDisplay: UInt32?
    /// The focused pid when the last screenshot was taken (screenpipe's `last_screenshot_focus_pid`).
    private var lastScreenshotPID: Int32?
    private var consecutiveErrors = 0

    public init(now: ContinuousClock.Instant) {
        scheduler = CaptureScheduler(now: now)
        probe = VisualChangeProbe(now: now)
        liveness = StreamLivenessWatch(now: now)
    }

    public var isQueueEmpty: Bool { queue.isEmpty }

    public mutating func push(_ request: TriggerRequest) {
        queue.push(request)
    }

    /// Drops buffered triggers and the held soft checkpoint (the recording gate closed, as
    /// screenpipe drains its channel while paused). Their events stay unlinked.
    public mutating func discardPending() {
        _ = queue.drain()
        _ = scheduler.discardDeferred()
    }

    /// The step for this pass. `canProbe` is false when no visual check is possible (no Screen
    /// Recording); `lastKeyDownAt` is the last key-down the Recorder saw.
    public mutating func next(now: ContinuousClock.Instant, lastKeyDownAt: ContinuousClock.Instant?, canProbe: Bool) -> Step {
        if let request = queue.drain() ?? scheduler.pollActivity(now: now) {
            return decide(request, now: now)
        }
        // Screenpipe's `should_run_visual_check`: only when this pass found no trigger at all.
        if canProbe, probe.isDue(now: now, triggerPending: false, canCapture: scheduler.canCapture(now: now), lastKeyDownAt: lastKeyDownAt) {
            return .visualCheck
        }
        return .none
    }

    /// Finishes a visual check with the probe's frame, nil when getting it failed or timed out
    /// (the check still counts). A change above the threshold requests `.visualChange`.
    public mutating func visualCheck(_ frame: BGRAFrame?, now: ContinuousClock.Instant) -> Step {
        guard probe.check(frame, now: now) else { return .none }
        return decide(TriggerRequest(.visualChange), now: now)
    }

    /// Whether a capture with this window-text hash should be stored (`CaptureScheduler.shouldStore`).
    public func shouldStore(hash: Int64?, trigger: CaptureTrigger, now: ContinuousClock.Instant) -> Bool {
        scheduler.shouldStore(hash: hash, trigger: trigger, now: now)
    }

    /// Screenpipe's `context_changed`: when the focused app differs from the one at the last
    /// screenshot, the capture settles first and takes fresh pixels, as do the triggers that
    /// `capture_needs_fresh_pixels`. Only asked when a screenshot will be taken.
    public func screenshotPlan(trigger: CaptureTrigger, focusedPID: Int32?) -> ScreenshotPlan {
        let contextChanged = focusedPID != lastScreenshotPID
        return ScreenshotPlan(settle: contextChanged, fresh: contextChanged || trigger.needsFreshPixels)
    }

    /// Records a screenshot taken for a capture: `focusedPID` is the focused app read right after
    /// it, the frame becomes the visual reference (cleared first when the display changed), and
    /// the stream's delivery sequence feeds the liveness watch. Returns true when the stream looks
    /// frozen and must be rebuilt.
    public mutating func screenshotTaken(
        _ frame: BGRAFrame?, display: UInt32, focusedPID: Int32?, sequence: UInt64?, now: ContinuousClock.Instant
    ) -> Bool {
        lastScreenshotPID = focusedPID
        if display != lastDisplay {
            probe.reset()
            lastDisplay = display
        }
        if let frame { probe.seed(frame) }
        return liveness.observe(sequence: sequence, now: now)
    }

    /// Ends a capture attempt. `tokens` are the attempt's events.
    public mutating func finish(_ outcome: Outcome, tokens: [UUID], now: ContinuousClock.Instant) -> Finish {
        scheduler.markCaptured(now: now)
        switch outcome {
        case .stored(let frameID, let hash):
            consecutiveErrors = 0
            scheduler.recordStored(hash: hash, now: now)
            lastStoredFrameID = frameID
            return Finish()
        case .deduped, .discarded:
            consecutiveErrors = 0
            return Finish(link: link(tokens))
        case .failed:
            consecutiveErrors += 1
            guard consecutiveErrors >= Self.backoffAfterErrors else { return Finish() }
            return Finish(backoff: min(.seconds(consecutiveErrors / Self.backoffAfterErrors), Self.maxBackoff))
        }
    }

    private mutating func decide(_ request: TriggerRequest, now: ContinuousClock.Instant) -> Step {
        switch scheduler.decide(request, now: now) {
        case .capture(let capture): .capture(capture)
        case .deferred: .none
        case .debounced(let tokens): link(tokens) ?? .none
        }
    }

    private func link(_ tokens: [UUID]) -> Step? {
        guard !tokens.isEmpty, let lastStoredFrameID else { return nil }
        return .link(tokens: tokens, frameID: lastStoredFrameID)
    }
}
