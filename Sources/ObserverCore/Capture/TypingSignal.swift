import os

/// "The user is typing": the visual check runs only after `VisualChangeProbe.keyboardQuietWindow`
/// without a key-down. `InputTap` writes every key-down from its callback, in any app and while
/// paused (no visual check runs while paused), and `CaptureLoop` reads it on each pass.
package final class TypingSignal: Sendable {
    private let lastKeyDown = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)

    package init() {}

    package func keyDown(at instant: ContinuousClock.Instant) {
        lastKeyDown.withLock { $0 = instant }
    }

    /// A key went down less than `VisualChangeProbe.keyboardQuietWindow` before `now`.
    package func isTyping(now: ContinuousClock.Instant) -> Bool {
        guard let last = lastKeyDown.withLock({ $0 }) else { return false }
        return now - last < VisualChangeProbe.keyboardQuietWindow
    }
}
