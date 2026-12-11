import CoreGraphics
import Foundation
import ObserverCore
import os

/// A listen-only event tap on its own run-loop thread, as screenpipe's `InstalledTap`.
///
/// The callback only copies fields out of the `CGEvent` into a `RawInput` and yields it into a
/// bounded stream without waiting; it never makes AX calls. When the consumer falls behind, new
/// input is dropped and input already accepted is kept (`.bufferingOldest`).
///
/// Like screenpipe's `tap_callback`, it reads the current focus (a lock-protected snapshot, no IPC)
/// and stamps it on the input. Keys, moves and scrolls are dropped right there when the policy
/// refuses that focus, so typing in an excluded app is never queued, even if the consumer reads it
/// after the user has switched away. Clicks are kept: macOS delivers a mouse-down before the
/// focus moves, so `ClickAttributor` checks them against the app under the pointer.
///
/// Deliberate difference: the tap sits at `cgAnnotatedSessionEventTap`, not screenpipe's
/// session location. At the session location macOS hasn't routed the event yet, so a mouse-down's
/// target pid is the frontmost app and its receiver window (field 92) is empty. Screenpipe's pid
/// cross-check then drops every first click into a background window, the Dock or the desktop,
/// and its Safari receiver-window fallback never applies. The annotated location is the same
/// session-wide stream after macOS has attached the receiving app and window, which is what
/// screenpipe's click code assumes it reads (verified on macOS 26).
///
/// The tap needs Input Monitoring. One instance taps once: `start()`, then `stop()`, which ends
/// `inputs`.
///
/// Guarantee: `inputs` never holds a key, move or scroll whose focus fails `allowsFocusEvents`;
/// clicks are unchecked here and are judged by `ClickAttributor`.
public final class InputTap: @unchecked Sendable {
    /// How much input may wait for the consumer.
    public static let bufferSize = 1024

    /// Undocumented `CGEventField` 92: the WindowServer id of the window receiving the event
    /// (screenpipe's `CG_EVENT_RECEIVER_WINDOW_ID`).
    static let receiverWindowField = CGEventField(rawValue: 92)!

    public let inputs: AsyncStream<RawInput>
    private let box: TapBox
    private let captureMouseMove: Bool
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private let finished = DispatchSemaphore(value: 0)

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "input-tap")

    /// Mouse moved and dragged events are tapped only when `captureMouseMove` is on, as in
    /// screenpipe's event mask. `focus` returns the current `FocusTracker` snapshot and is called
    /// on the tap thread for every event, so it must not block.
    public init(captureMouseMove: Bool, policy: PrivacyPolicy, focus: @escaping @Sendable () -> FocusSnapshot) {
        self.captureMouseMove = captureMouseMove
        let (stream, continuation) = AsyncStream.makeStream(of: RawInput.self, bufferingPolicy: .bufferingOldest(Self.bufferSize))
        inputs = stream
        box = TapBox(continuation: continuation, policy: policy, focus: focus)
    }

    /// Creates the tap and starts its thread. Returns false when the tap can't be created, which
    /// means Input Monitoring is not granted; screenpipe trusts this over `CGPreflightListenEventAccess`.
    public func start() -> Bool {
        let created = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: false)
        let mask = Self.eventMask(captureMouseMove: captureMouseMove)
        let thread = Thread { [self] in
            let port = CGEvent.tapCreate(
                tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: tapCallback,
                userInfo: Unmanaged.passUnretained(box).toOpaque())
            guard let port, let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
                created.signal()
                finished.signal()
                return
            }
            box.port = port
            let loop = CFRunLoopGetCurrent()!
            CFRunLoopAddSource(loop, source, .defaultMode)
            lock.withLock { runLoop = loop }
            result.withLock { $0 = true }
            created.signal()

            CFRunLoopRun()

            // Screenpipe's teardown order: disable, remove and invalidate the source, invalidate the
            // port, then one more run-loop pass so nothing is left pending.
            CGEvent.tapEnable(tap: port, enable: false)
            CFRunLoopRemoveSource(loop, source, .defaultMode)
            CFRunLoopSourceInvalidate(source)
            CFMachPortInvalidate(port)
            box.port = nil
            CFRunLoopRunInMode(.defaultMode, 0, true)
            finished.signal()
        }
        thread.name = "com.neuroprod.observer.input-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        created.wait()
        return result.withLock { $0 }
    }

    /// Removes the tap, waits for its thread to finish, and ends `inputs`.
    public func stop() {
        let loop = lock.withLock { () -> CFRunLoop? in
            defer { runLoop = nil }
            return runLoop
        }
        if let loop {
            CFRunLoopStop(loop)
            CFRunLoopWakeUp(loop)
            _ = finished.wait(timeout: .now() + 2)
        }
        box.continuation.finish()
    }

    static func eventMask(captureMouseMove: Bool) -> CGEventMask {
        var types: [CGEventType] = [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]
        if captureMouseMove {
            types += [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        }
        return types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
    }

    /// Copies what the pipeline needs out of an event; nil for event types it doesn't use.
    static func rawInput(type: CGEventType, event: CGEvent, focus: FocusSnapshot) -> RawInput? {
        let kind: RawInput.Kind
        switch type {
        case .leftMouseDown, .rightMouseDown:
            kind = .mouseDown(
                button: type == .leftMouseDown ? 0 : 1,
                clickCount: Int(event.getIntegerValueField(.mouseEventClickState)))
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            kind = .mouseMoved
        case .keyDown:
            var length = 0
            var buffer = [UniChar](repeating: 0, count: 16)
            event.keyboardGetUnicodeString(maxStringLength: buffer.count, actualStringLength: &length, unicodeString: &buffer)
            kind = .keyDown(
                keyCode: UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode)),
                characters: String(utf16CodeUnits: buffer, count: min(length, buffer.count)))
        case .scrollWheel:
            // Integer line deltas, cast as screenpipe does (`field_i64 as i16`).
            kind = .scroll(
                deltaX: Int16(truncatingIfNeeded: event.getIntegerValueField(.scrollWheelEventDeltaAxis2)),
                deltaY: Int16(truncatingIfNeeded: event.getIntegerValueField(.scrollWheelEventDeltaAxis1)))
        default:
            return nil
        }
        let location = event.location
        let window = event.getIntegerValueField(receiverWindowField)
        return RawInput(
            kind: kind, x: location.x, y: location.y,
            modifiers: Modifiers(cgEventFlags: event.flags.rawValue),
            targetPID: Int32(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID)),
            receiverWindowID: window > 0 ? UInt32(truncatingIfNeeded: window) : nil,
            uptime: .now, timestamp: Date(), focus: focus)
    }
}

/// State the C callback reaches through its `userInfo` pointer.
private final class TapBox: @unchecked Sendable {
    let continuation: AsyncStream<RawInput>.Continuation
    let policy: PrivacyPolicy
    let focus: @Sendable () -> FocusSnapshot
    /// Set on the tap thread before the run loop starts and cleared after it stops.
    var port: CFMachPort?

    init(continuation: AsyncStream<RawInput>.Continuation, policy: PrivacyPolicy, focus: @escaping @Sendable () -> FocusSnapshot) {
        self.continuation = continuation
        self.policy = policy
        self.focus = focus
    }
}

private func tapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let box = Unmanaged<TapBox>.fromOpaque(userInfo).takeUnretainedValue()
    switch type {
    case .tapDisabledByTimeout:
        // The system disables a slow tap; screenpipe re-enables it.
        InputTap.logger.warning("event tap disabled by timeout; re-enabling")
        if let port = box.port { CGEvent.tapEnable(tap: port, enable: true) }
    case .tapDisabledByUserInput:
        // Screenpipe only logs this one (e.g. Secure Keyboard Entry).
        InputTap.logger.notice("event tap disabled by user input")
    default:
        let focus = box.focus()
        let isClick = type == .leftMouseDown || type == .rightMouseDown
        guard isClick || box.policy.allowsFocusEvents(focus.privacyTarget) else { break }
        if let input = InputTap.rawInput(type: type, event: event, focus: focus) {
            box.continuation.yield(input)
        }
    }
    return Unmanaged.passUnretained(event)
}
