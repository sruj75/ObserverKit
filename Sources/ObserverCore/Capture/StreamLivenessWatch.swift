/// Detects a frozen screen stream from its delivery sequence, so the capturer can rebuild it.
///
/// Port of screenpipe's `StreamLivenessWatch`. A live ScreenCaptureKit stream calls back at its frame
/// interval even on a static screen (idle-status samples), and the sequence counts every callback.
/// A sequence that stays flat across captures for 4 s means the callback has wedged and the latest
/// frame is stale. Recoveries are at least 30 s apart.
public struct StreamLivenessWatch: Sendable {
    /// Screenpipe's `STREAM_STALL_TIMEOUT`.
    public static let stallTimeout: Duration = .seconds(4)
    /// Screenpipe's `STREAM_RECOVERY_COOLDOWN`.
    public static let recoveryCooldown: Duration = .seconds(30)

    private var lastSequence: UInt64?
    private var lastAdvance: ContinuousClock.Instant
    private var lastRecovery: ContinuousClock.Instant?

    public init(now: ContinuousClock.Instant) {
        lastAdvance = now
    }

    /// Feeds the stream's delivery sequence, read right after a capture; nil when no stream exists.
    /// Returns true when the stream looks frozen and should be rebuilt now.
    public mutating func observe(sequence: UInt64?, now: ContinuousClock.Instant) -> Bool {
        guard let sequence else {
            // No stream (released or rebuilding): nothing to judge.
            lastSequence = nil
            lastAdvance = now
            return false
        }
        // Any change, including a reset to 0 after a rebuild, means the stream is delivering.
        if lastSequence != sequence {
            lastSequence = sequence
            lastAdvance = now
            return false
        }
        guard now - lastAdvance >= Self.stallTimeout else { return false }
        if let lastRecovery, now - lastRecovery < Self.recoveryCooldown { return false }
        lastRecovery = now
        // Measure the next stall from the rebuild.
        lastAdvance = now
        return true
    }
}
