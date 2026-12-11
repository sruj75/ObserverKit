import Foundation

/// What the user lets the Recorder record, with screenpipe's defaults (design §9).
public struct RecorderSettings: Sendable, Equatable {
    public var recordTypedText: Bool
    public var captureKeystrokes: Bool
    public var captureMouseMove: Bool
    public var captureClipboard: Bool
    public var captureClipboardContent: Bool

    public init(
        recordTypedText: Bool = true, captureKeystrokes: Bool = false, captureMouseMove: Bool = false,
        captureClipboard: Bool = true, captureClipboardContent: Bool = true
    ) {
        self.recordTypedText = recordTypedText
        self.captureKeystrokes = captureKeystrokes
        self.captureMouseMove = captureMouseMove
        self.captureClipboard = captureClipboard
        self.captureClipboardContent = captureClipboardContent
    }
}

/// Something the Recorder actor must do.
public enum RecorderOutput: Sendable, Equatable {
    /// Store this event (`EventWriter.append`).
    case event(UIEvent)
    /// Ask the capture loop for a frame.
    case trigger(TriggerRequest)
    /// Read the pasteboard for a Cmd+C/X/V (`ClipboardMonitor.request`).
    case clipboardRequest(ClipboardOperation)
    /// Resolve this mouse-down (`ClickAttributor`) and hand the result to `click`.
    case attributeClick(RawInput)
}

/// The recording gate opened or closed.
public enum GateChange: Sendable, Equatable {
    /// A new session started; run these outputs (the `app_switch` checkpoint).
    case opened([RecorderOutput])
    /// Buffered typing and scrolling were discarded; the capture side should drop its pending
    /// triggers and release the stream.
    case closed
}

/// Turns input, focus and clipboard activity into events and capture triggers: the decisions of
/// screenpipe's recorder (`key-down flow`, `text_buffer.rs`, `scroll.rs`, the move throttle),
/// without timers or I/O. The Recorder actor arms a timer for `deadline` and runs the outputs.
///
/// Privacy is enforced where the data is read, so this type does not check it again:
/// - `InputTap` never delivers a key, move or scroll whose focus fails `allowsFocusEvents`.
/// - `FocusTracker` emits focus changes only for allowed apps.
/// - `ClipboardMonitor` delivers only changes whose focus passed and stayed the same.
/// - `ClickAttributor` returns only clicks that pass `allowsClick`.
/// - `TextBuffer` redacts every burst at flush; `UIEvent.clipboard` and `ElementContext` redact
///   their text.
///
/// What it adds: the recording gate (user pause and system suspension, which discard buffered
/// typing and scrolling), dropping anything stamped before the gate last opened, sessions, and the
/// settings toggles. Keys, text, moves and scrolls are attributed to `RawInput.focus`, the focus
/// when the tap saw them.
public struct RecorderCore: Sendable {
    public var settings: RecorderSettings
    public private(set) var sessionID: UUID
    private var sessionStart: Date
    private var gateOpenedAt: Date
    private var userPaused: Bool
    private var systemSuspended: Bool
    private var text: TextBuffer
    private var scroll = ScrollBuffer()
    private var moves = MouseMoveThrottle()
    /// The last key-down seen, for the visual check's quiet window.
    public private(set) var lastKeyDownAt: ContinuousClock.Instant?

    public init(
        settings: RecorderSettings = RecorderSettings(), userPaused: Bool = false, systemSuspended: Bool = false,
        now: Date, sessionID: UUID = UUID(), redact: @escaping @Sendable (String) -> String = PIIRedactor.redact
    ) {
        self.settings = settings
        self.userPaused = userPaused
        self.systemSuspended = systemSuspended
        self.sessionID = sessionID
        sessionStart = now
        gateOpenedAt = now
        text = TextBuffer(redact: redact)
    }

    /// `!userPaused && !systemSuspended`.
    public var isRecording: Bool { !userPaused && !systemSuspended }

    /// When the open typing burst or scroll gesture ends on its own; call `flushDue` then.
    public var deadline: ContinuousClock.Instant? {
        [text.deadline, scroll.deadline].compactMap { $0 }.min()
    }

    // MARK: Input

    public mutating func input(_ input: RawInput) -> [RecorderOutput] {
        guard accepts(input.timestamp) else { return [] }
        let context = EventContext(appName: input.focus.appName, windowTitle: input.focus.windowTitle)
        let stamp = stamp(input.timestamp)
        switch input.kind {
        case .mouseDown:
            return [.attributeClick(input)]

        case .mouseMoved:
            guard settings.captureMouseMove, moves.accept(x: input.x, y: input.y) else { return [] }
            return [.event(UIEvent(stamp: stamp, context: context, kind: .move(x: Self.coordinate(input.x), y: Self.coordinate(input.y))))]

        case .scroll(let deltaX, let deltaY):
            let tick = ScrollTick(
                targetPID: input.targetPID, x: Self.coordinate(input.x), y: Self.coordinate(input.y),
                deltaX: Int(deltaX), deltaY: Int(deltaY),
                focusedPID: input.focus.pid, focused: context, stamp: stamp)
            return scroll.push(tick, now: input.uptime).map(scrollEnded) ?? []

        case .keyDown(let keyCode, let characters):
            lastKeyDownAt = input.uptime
            var outputs: [RecorderOutput] = []
            if settings.captureClipboard, let operation = ClipboardOperation(shortcutKeyCode: keyCode, modifiers: input.modifiers) {
                outputs.append(.clipboardRequest(operation))
            }
            if let typed = TextInputFilter.typedKey(keyCode: keyCode, characters: characters, modifiers: input.modifiers) {
                if let burst = text.push(typed, context: context, stamp: stamp, now: input.uptime) {
                    outputs += textEnded(burst)
                }
            } else if settings.captureKeystrokes {
                // Screenpipe's key-down flow: a key that adds no text is a `key` event.
                let event = UIEvent(stamp: stamp, context: context, kind: .key(keyCode: keyCode, modifiers: input.modifiers))
                outputs += [.event(event), .trigger(TriggerRequest(.keyPress, tokens: [event.token]))]
            }
            return outputs
        }
    }

    /// A mouse-down attributed by `ClickAttributor` (which applied `allowsClick`).
    public mutating func click(
        _ input: RawInput, appName: String, windowTitle: String, element: ElementContext?, browserURL: String?
    ) -> [RecorderOutput] {
        guard accepts(input.timestamp), case .mouseDown(let button, let clickCount) = input.kind else { return [] }
        let event = UIEvent.click(
            x: Self.coordinate(input.x), y: Self.coordinate(input.y), button: button, clickCount: clickCount,
            modifiers: input.modifiers, appName: appName, windowTitle: windowTitle, browserURL: browserURL,
            element: element, stamp: stamp(input.timestamp))
        return [.event(event), .trigger(TriggerRequest(.click, tokens: [event.token]))]
    }

    // MARK: Focus and clipboard

    public mutating func appSwitch(name: String, pid: Int32, element: ElementContext?, timestamp: Date) -> [RecorderOutput] {
        guard accepts(timestamp) else { return [] }
        let event = UIEvent.appSwitch(name: name, pid: pid, element: element, stamp: stamp(timestamp))
        return [.event(event), .trigger(TriggerRequest(.appSwitch, tokens: [event.token]))]
    }

    public mutating func windowFocus(app: String, title: String?, element: ElementContext?, timestamp: Date) -> [RecorderOutput] {
        guard accepts(timestamp) else { return [] }
        let event = UIEvent.windowFocus(app: app, title: title, element: element, stamp: stamp(timestamp))
        return [.event(event), .trigger(TriggerRequest(.windowFocus, tokens: [event.token]))]
    }

    /// A pasteboard change from `ClipboardMonitor`, attributed to the focus it happened in. The
    /// text is dropped when clipboard-content recording is off.
    public mutating func clipboard(_ operation: ClipboardOperation, text: String?, focus: FocusSnapshot, timestamp: Date) -> [RecorderOutput] {
        guard settings.captureClipboard, accepts(timestamp) else { return [] }
        let event = UIEvent.clipboard(
            operation, content: settings.captureClipboardContent ? text : nil,
            context: EventContext(appName: focus.appName, windowTitle: focus.windowTitle), stamp: stamp(timestamp))
        return [.event(event), .trigger(TriggerRequest(.clipboard, tokens: [event.token]))]
    }

    // MARK: Buffers

    /// Ends the typing burst and scroll gesture whose deadline has passed.
    public mutating func flushDue(now: ContinuousClock.Instant) -> [RecorderOutput] {
        (text.flushIfDue(now: now).map(textEnded) ?? []) + (scroll.flushIfDue(now: now).map(scrollEnded) ?? [])
    }

    /// Ends everything buffered now (shutdown).
    public mutating func flushAll() -> [RecorderOutput] {
        (text.flush().map(textEnded) ?? []) + (scroll.flush().map(scrollEnded) ?? [])
    }

    // MARK: Gate

    public mutating func setUserPaused(_ paused: Bool, now: Date) -> GateChange? {
        updateGate(now: now) { $0.userPaused = paused }
    }

    public mutating func setSystemSuspended(_ suspended: Bool, now: Date) -> GateChange? {
        updateGate(now: now) { $0.systemSuspended = suspended }
    }

    private mutating func updateGate(now: Date, _ change: (inout RecorderCore) -> Void) -> GateChange? {
        let wasRecording = isRecording
        change(&self)
        switch (wasRecording, isRecording) {
        case (true, false):
            text.discard()
            scroll.discard()
            return .closed
        case (false, true):
            // A new session, and a checkpoint so the first frame shows where recording resumed.
            sessionID = UUID()
            sessionStart = now
            gateOpenedAt = now
            return .opened([.trigger(TriggerRequest(.appSwitch))])
        default:
            return nil
        }
    }

    // MARK: Helpers

    /// Recording, and the activity happened after the gate last opened: input queued during a pause
    /// is never recorded once recording resumes.
    private func accepts(_ timestamp: Date) -> Bool {
        isRecording && timestamp >= gateOpenedAt
    }

    private func stamp(_ timestamp: Date) -> EventStamp {
        let elapsed = timestamp.timeIntervalSince(sessionStart) * 1000
        return EventStamp(timestamp: timestamp, sessionID: sessionID, relativeMs: max(0, Int64(elapsed.rounded(.down))))
    }

    /// A text burst ended: always a `typing_pause` checkpoint; the event only when typed-text
    /// recording is on.
    private func textEnded(_ burst: UIEvent) -> [RecorderOutput] {
        guard settings.recordTypedText else { return [.trigger(TriggerRequest(.typingPause))] }
        return [.event(burst), .trigger(TriggerRequest(.typingPause, tokens: [burst.token]))]
    }

    private func scrollEnded(_ gesture: UIEvent) -> [RecorderOutput] {
        [.event(gesture), .trigger(TriggerRequest(.scrollStop, tokens: [gesture.token]))]
    }

    /// Screen points to stored integers, truncated as screenpipe's `as i32`.
    static func coordinate(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return Int(max(Double(Int32.min), min(Double(Int32.max), value)).rounded(.towardZero))
    }
}
