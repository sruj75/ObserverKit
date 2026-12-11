/// Aggregates keystrokes into typing bursts: a port of screenpipe's `text_buffer.rs`.
///
/// A burst ends after `idleTimeout` without a keystroke, or when the app name or window title changes.
/// It keeps the context and stamp from its first keystroke, so a late flush never relabels earlier text.
///
/// The caller arms a timer for `deadline` and calls `flushIfDue(now:)`. Screenpipe drains its buffer
/// every 10 ms on the tap thread; our timer runs on an actor and can fire late, so `push` also ends
/// an idle burst itself instead of relying on timer accuracy (as screenpipe's `ScrollBuffer` does).
///
/// Backspace erases one Unicode scalar, as screenpipe pops one Rust `char`.
///
/// Every emitted burst has already passed through `redact` (PII removal, `PIIRedactor.redact` by
/// default), applied once at flush as screenpipe does, so an event from this buffer is ready to store.
///
/// The Recorder requests a `typing_pause` trigger for every flushed burst, and drops the
/// event itself when typed-text recording is off.
public struct TextBuffer: Sendable {
    public let idleTimeout: Duration
    private let redact: @Sendable (String) -> String

    private struct Burst {
        var text = String.UnicodeScalarView()
        let context: EventContext
        let stamp: EventStamp
        var lastInput: ContinuousClock.Instant
    }

    /// The open burst; never holds empty text.
    private var current: Burst?

    public init(
        idleTimeout: Duration = .milliseconds(300),
        redact: @escaping @Sendable (String) -> String = PIIRedactor.redact
    ) {
        self.idleTimeout = idleTimeout
        self.redact = redact
    }

    /// When the open burst goes idle, or nil if nothing is buffered.
    public var deadline: ContinuousClock.Instant? {
        current.map { $0.lastInput + idleTimeout }
    }

    /// Adds a keystroke. Returns the previous burst when it went idle or targeted a different app or window.
    public mutating func push(
        _ key: TypedKey,
        context: EventContext,
        stamp: EventStamp,
        now: ContinuousClock.Instant
    ) -> UIEvent? {
        var finished: UIEvent?
        if let burst = current, let deadline,
           now >= deadline || burst.context != context {
            finished = flush()
        }

        switch key {
        case .text(let characters):
            var burst = current ?? Burst(context: context, stamp: stamp, lastInput: now)
            burst.text.append(contentsOf: characters.unicodeScalars)
            burst.lastInput = now
            current = burst
        case .backspace:
            guard var burst = current else { break }
            burst.text.removeLast()
            burst.lastInput = now
            current = burst.text.isEmpty ? nil : burst
        }
        return finished
    }

    /// Flushes the burst if `deadline` has passed.
    public mutating func flushIfDue(now: ContinuousClock.Instant) -> UIEvent? {
        guard let deadline, now >= deadline else { return nil }
        return flush()
    }

    /// Ends the burst now, redacting its text. Returns nil if nothing is buffered.
    public mutating func flush() -> UIEvent? {
        guard let burst = current else { return nil }
        current = nil
        return UIEvent(stamp: burst.stamp, context: burst.context, kind: .text(redact(String(burst.text))))
    }

    /// Drops any buffered text without emitting it (pause, lock).
    public mutating func discard() {
        current = nil
    }
}
