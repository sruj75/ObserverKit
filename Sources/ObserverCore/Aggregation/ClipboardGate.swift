/// Records each pasteboard change at most once: a port of screenpipe's `ClipboardDelivery` watermark,
/// shared by the Cmd+C/X/V path and the 750 ms poll.
///
/// It starts at the pasteboard's change count when recording starts, so content copied before
/// launch is never recorded. Whichever path sees a change second carries a change count that is
/// not newer than the last admitted one and is dropped. Pastes pass `nil` and are always
/// admitted, since pasting twice is two actions.
///
/// Call `admit` before the privacy decision, and record the event only if it is admitted and
/// allowed. A copy blocked by privacy (for example in an excluded app) then still uses up its
/// change count, so the poll cannot record it later under whatever app is focused by then.
/// Screenpipe advances its watermark only on delivery and has that race; we close it on purpose.
public struct ClipboardGate: Sendable {
    private var lastAdmitted: Int?

    /// `initialChangeCount` is `NSPasteboard.general.changeCount` at recording start, or nil if unknown.
    public init(initialChangeCount: Int?) {
        lastAdmitted = initialChangeCount
    }

    /// Admits the change and advances the watermark, or returns false for an already-seen change.
    public mutating func admit(changeCount: Int?) -> Bool {
        guard let changeCount else { return true }
        if let lastAdmitted, changeCount <= lastAdmitted { return false }
        lastAdmitted = changeCount
        return true
    }
}
