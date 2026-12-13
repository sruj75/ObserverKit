/// Records each pasteboard change at most once. A change-count watermark shared by the Cmd+C/X/V
/// path and the 750 ms poll.
///
/// It starts at the pasteboard's change count when recording starts, so content copied before
/// launch is never recorded. Whichever path sees a change second carries a change count that is
/// not newer than the last admitted one and is dropped. Pastes pass `nil` and are always
/// admitted, since pasting twice is two actions.
///
/// Call `admit` only for an event that passed the privacy check, so the watermark advances only on
/// delivery. A change the monitor passes over (clipboard off, a refused focus, a focus change during
/// the read) is `skip`ped, so no later read can admit it: a Cmd+C that writes nothing would
/// otherwise read the passed-over content with its change count and record it.
package struct ClipboardGate: Sendable {
    private var lastAdmitted: Int?

    /// `initialChangeCount` is `NSPasteboard.general.changeCount` at recording start, or nil if unknown.
    package init(initialChangeCount: Int?) {
        lastAdmitted = initialChangeCount
    }

    /// Never admits a change up to `changeCount`.
    package mutating func skip(through changeCount: Int) {
        lastAdmitted = max(lastAdmitted ?? changeCount, changeCount)
    }

    /// Admits the change and advances the watermark, or returns false for an already-seen change.
    package mutating func admit(changeCount: Int?) -> Bool {
        guard let changeCount else { return true }
        if let lastAdmitted, changeCount <= lastAdmitted { return false }
        lastAdmitted = changeCount
        return true
    }
}
