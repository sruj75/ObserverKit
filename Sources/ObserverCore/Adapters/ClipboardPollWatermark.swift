/// The clipboard poll's change-count watermark, as screenpipe's `run_clipboard_poller`.
///
/// A tick reads the pasteboard only when its change count moved past the watermark. The watermark
/// advances when the focus refuses the change (it is never read, and not retried) or when a read
/// saw the pasteboard; a read that failed (an unstable change count) leaves it, so the next tick
/// retries. Admission and de-duplication are `ClipboardGate`'s.
public struct ClipboardPollWatermark: Sendable {
    public private(set) var lastSeen: Int

    /// Seeded with the change count at start, so content copied before is never read.
    public init(seed: Int) {
        lastSeen = seed
    }

    public mutating func reseed(_ changeCount: Int) {
        lastSeen = changeCount
    }

    /// Whether this tick reads the pasteboard. A change the focus refuses advances the watermark.
    public mutating func shouldRead(changeCount: Int, focusAllowed: Bool) -> Bool {
        guard changeCount != lastSeen else { return false }
        guard focusAllowed else {
            lastSeen = changeCount
            return false
        }
        return true
    }

    /// Records a read: `observed` is the change count it saw, nil when nothing was read.
    public mutating func didRead(observed: Int?) {
        if let observed { lastSeen = observed }
    }
}
