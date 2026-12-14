import Foundation

/// When to capture a frame and whether to store it.
///
/// `CaptureDecisions` drives it for `CaptureLoop`, one pass per tick:
/// 1. If `TriggerQueue` is empty, sleep `pollInterval`; then `drain` it.
/// 2. With nothing drained, ask `pollActivity(now:)` (idle, then the held soft checkpoint), then
///    `VisualChangeProbe.isDue` with `canCapture(now:)` for `.visualChange`.
/// 3. `decide` the request. On `.debounced`, link the tokens to the last stored frame.
/// 4. After every capture attempt (stored, deduped, failed or discarded), call `markCaptured(now:)`.
/// 5. Before writing a frame, ask `shouldStore`; after writing it, call `recordStored`.
package struct CaptureScheduler: Sendable {
    /// The capture loop's sleep when no trigger is buffered.
    package static let pollInterval: Duration = .milliseconds(250)
    /// Minimum time between captures.
    package static let minCaptureInterval: Duration = .milliseconds(200)
    /// Floor for soft checkpoints, measured from the last capture of any kind.
    package static let checkpointMinInterval: Duration = .milliseconds(1500)
    /// Time without a capture before an idle capture.
    package static let idleCaptureInterval: Duration = .seconds(30)
    /// Time after the last stored frame when dedup stops applying.
    package static let dedupWindow: Duration = .seconds(30)
    /// Wait before taking the screenshot when the focused app changed since the last one, so the new
    /// app has drawn.
    package static let contextCaptureSettle: Duration = .milliseconds(750)

    package enum Decision: Sendable, Equatable {
        /// Capture now. Tokens of a deferred soft checkpoint are merged in.
        case capture(TriggerRequest)
        /// A soft checkpoint inside its floor: held, not dropped, until `until`.
        case deferred(until: ContinuousClock.Instant)
        /// Inside the 200 ms debounce: no capture. The screen is unchanged, so these tokens link to
        /// the last stored frame.
        case debounced(tokens: [UUID])
    }

    private var lastCaptureAt: ContinuousClock.Instant
    private var lastStoredAt: ContinuousClock.Instant
    private var lastContentHash: Int64?
    private var deferred: TriggerRequest?

    package init(now: ContinuousClock.Instant) {
        lastCaptureAt = now
        lastStoredAt = now
    }

    /// When the held soft checkpoint may run, or nil if none is held.
    var deferredDueAt: ContinuousClock.Instant? {
        deferred.map { _ in lastCaptureAt + Self.checkpointMinInterval }
    }

    /// Whether no capture has been attempted for 30 s.
    package func needsIdleCapture(now: ContinuousClock.Instant) -> Bool {
        now - lastCaptureAt >= Self.idleCaptureInterval
    }

    /// The request for a tick that drained no trigger: an idle capture if one is due, otherwise the
    /// held soft checkpoint once its floor has passed. A held checkpoint's tokens join the idle
    /// capture in `decide`.
    package mutating func pollActivity(now: ContinuousClock.Instant) -> TriggerRequest? {
        if needsIdleCapture(now: now) { return TriggerRequest(.idle) }
        return promoteDeferred(now: now)
    }

    /// Whether the 200 ms debounce has passed. Also gates the visual probe.
    package func canCapture(now: ContinuousClock.Instant) -> Bool {
        now - lastCaptureAt >= Self.minCaptureInterval
    }

    package mutating func decide(_ request: TriggerRequest, now: ContinuousClock.Instant) -> Decision {
        // The first frame of a new app or window is never deduped against a stale hash.
        if request.trigger == .appSwitch || request.trigger == .windowFocus {
            lastContentHash = nil
        }

        // Soft checkpoints inside their floor are held; the latest kind wins and tokens accumulate.
        if request.trigger.isSoftCheckpoint, now - lastCaptureAt < Self.checkpointMinInterval {
            deferred = TriggerRequest(request.trigger, tokens: (deferred?.tokens ?? []) + request.tokens)
            return .deferred(until: lastCaptureAt + Self.checkpointMinInterval)
        }

        guard canCapture(now: now) || request.trigger.isCheckpoint else {
            return .debounced(tokens: request.tokens)
        }
        // This capture shows the current screen, so it is the checkpoint a held trigger was waiting for.
        var capture = request
        if let held = deferred.take() {
            capture.tokens += held.tokens
        }
        return .capture(capture)
    }

    /// Releases the held soft checkpoint once its floor has passed, ready to capture.
    /// Returns nil if none is held or it is not yet due.
    mutating func promoteDeferred(now: ContinuousClock.Instant) -> TriggerRequest? {
        guard let due = deferredDueAt, now >= due else { return nil }
        return deferred.take()
    }

    /// Drops the held soft checkpoint (the recording gate closed) and returns its tokens.
    package mutating func discardDeferred() -> [UUID] {
        deferred.take()?.tokens ?? []
    }

    /// Records a capture attempt, whatever its outcome. Restarts the debounce, checkpoint and idle clocks.
    package mutating func markCaptured(now: ContinuousClock.Instant) {
        lastCaptureAt = now
    }

    /// Whether a captured frame should be stored. `hash` is the window text's `ContentHash`,
    /// or nil when the window had no Accessibility text.
    ///
    /// A frame is skipped only when dedup applies (not a hard checkpoint, and under 30 s since the last
    /// stored frame) and its non-zero hash equals the previous stored frame's.
    package func shouldStore(hash: Int64?, trigger: CaptureTrigger, now: ContinuousClock.Instant) -> Bool {
        let dedupApplies = !trigger.isHardCheckpoint && now - lastStoredAt < Self.dedupWindow
        guard dedupApplies, let hash, hash != 0, let lastContentHash else { return true }
        return hash != lastContentHash
    }

    /// Records a stored frame and its `content_hash`: the Accessibility text's hash, or the OCR text's
    /// when the window had no Accessibility text, or nil when it had neither.
    package mutating func recordStored(hash: Int64?, now: ContinuousClock.Instant) {
        lastContentHash = hash
        lastStoredAt = now
    }
}
