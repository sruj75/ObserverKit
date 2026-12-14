import CoreGraphics
import Foundation
import ObserverCore
import os

/// A listen-only event tap on its own run-loop thread.
///
/// The callback only copies fields out of the `CGEvent` into a `RawInput` and yields it into a
/// bounded stream without waiting; it never makes AX calls. When the consumer falls behind, new
/// input is dropped and input already accepted is kept (`.bufferingOldest`).
///
/// It reads the current focus (a lock-protected snapshot, no IPC) and stamps it on the input. Keys,
/// moves and scrolls are dropped right there when the policy refuses that focus, so typing in an
/// excluded app is never queued, even if the consumer reads it after the user has switched away.
/// Clicks are kept: macOS delivers a mouse-down before the focus moves, so `ClickAttributor` checks
/// them against the app under the pointer.
///
/// The tap sits at `cgAnnotatedSessionEventTap`. At the plain session location macOS hasn't routed
/// the event yet, so a mouse-down's target pid is the frontmost app and its receiver window (field
/// 92) is empty: the click pid check would drop every first click into a background window, the
/// Dock or the desktop, and the Safari receiver-window fallback would never apply. The annotated
/// location is the same session-wide stream after macOS has attached the receiving app and window
/// (verified on macOS 26).
///
/// Mouse moved and dragged events are always tapped, and dropped in the callback, before the focus
/// is read, while `InputDemand.mouseMoves` is off: nothing is queued for them, so they can't push
/// keys out of the buffer, and turning moves on needs no new tap.
///
/// Every key-down is written to `TypingSignal` before the privacy check, so the visual check waits
/// while the user types in any app.
///
/// The tap needs Input Monitoring. One instance taps once: `start()`, then `stop()`, which ends
/// `inputs`.
///
/// Guarantee: `inputs` never holds a key, move or scroll whose focus fails `allowsFocusEvents`;
/// clicks are unchecked here and are judged by `ClickAttributor`.
package final class InputTap: @unchecked Sendable {
    /// How much input may wait for the consumer.
    package static let bufferSize = 1024

    /// Undocumented `CGEventField` 92: the WindowServer id of the window receiving the event.
    static let receiverWindowField = CGEventField(rawValue: 92)!

    package let inputs: AsyncStream<RawInput>
    private let box: TapBox
    private let lock = NSLock()
    private var runLoop: CFRunLoop?
    private let finished = DispatchSemaphore(value: 0)

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "input-tap")

    /// `demand` says whether mouse moves are delivered. `focus` returns the current `FocusTracker`
    /// snapshot. Both are read on the tap thread for every event, so they must not block.
    package init(
        demand: InputDemandSignal, typing: TypingSignal, policy: PrivacyPolicy,
        focus: @escaping @Sendable () -> FocusSnapshot
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: RawInput.self, bufferingPolicy: .bufferingOldest(Self.bufferSize))
        inputs = stream
        box = TapBox(continuation: continuation, demand: demand, typing: typing, policy: policy, focus: focus)
    }

    /// Creates the tap and starts its thread. Returns false when the tap can't be created, which
    /// means Input Monitoring is not granted. Trusted over `CGPreflightListenEventAccess`.
    package func start() -> Bool {
        let created = DispatchSemaphore(value: 0)
        let result = OSAllocatedUnfairLock(initialState: false)
        let mask = Self.eventMask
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

            // Teardown order: disable, remove and invalidate the source, invalidate the port, then
            // one more run-loop pass so nothing is left pending.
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
    package func stop() {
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

    static let moveTypes: Set<CGEventType> = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]

    static let eventMask: CGEventMask = ([.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel] + moveTypes)
        .reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }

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
            // Integer line deltas, truncated to 16 bits.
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
    let demand: InputDemandSignal
    let typing: TypingSignal
    let policy: PrivacyPolicy
    let focus: @Sendable () -> FocusSnapshot
    /// Set on the tap thread before the run loop starts and cleared after it stops.
    var port: CFMachPort?

    init(
        continuation: AsyncStream<RawInput>.Continuation, demand: InputDemandSignal, typing: TypingSignal,
        policy: PrivacyPolicy, focus: @escaping @Sendable () -> FocusSnapshot
    ) {
        self.continuation = continuation
        self.demand = demand
        self.typing = typing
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
        // The system disables a slow tap; re-enable it.
        InputTap.logger.warning("event tap disabled by timeout; re-enabling")
        if let port = box.port { CGEvent.tapEnable(tap: port, enable: true) }
    case .tapDisabledByUserInput:
        // Only logged, not re-enabled: Secure Input (password prompts, Secure Keyboard Entry)
        // disabled the tap, and those keystrokes must not be recorded.
        InputTap.logger.notice("event tap disabled by user input")
    case _ where InputTap.moveTypes.contains(type) && !box.demand.current.mouseMoves:
        break
    default:
        if type == .keyDown { box.typing.keyDown(at: .now) }
        let focus = box.focus()
        let isClick = type == .leftMouseDown || type == .rightMouseDown
        guard isClick || box.policy.allowsFocusEvents(focus.privacyTarget) else { break }
        if let input = InputTap.rawInput(type: type, event: event, focus: focus) {
            box.continuation.yield(input)
        }
    }
    return Unmanaged.passUnretained(event)
}
