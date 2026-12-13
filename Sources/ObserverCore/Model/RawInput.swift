import Foundation

/// One input event copied out of the event tap, before any interpretation.
///
/// The tap callback fills it from the `CGEvent` and the current `FocusSnapshot` and hands it on
/// without blocking. Coordinates are global screen points with the origin at the top-left of the
/// primary display, as `CGEvent` reports them. Plain values only, so `ObserverCore` stays free of
/// CoreGraphics.
package struct RawInput: Sendable, Equatable {
    package enum Kind: Sendable, Equatable {
        /// Left (`button` 0) or right (`button` 1) mouse-down, the only clicks recorded.
        case mouseDown(button: Int, clickCount: Int)
        /// Mouse moved, or dragged with a button held.
        case mouseMoved
        /// `characters` is the event's unicode string (`CGEvent.keyboardGetUnicodeString`).
        case keyDown(keyCode: UInt16, characters: String)
        /// Line deltas (`scrollWheelEventDeltaAxis2` / `Axis1`).
        case scroll(deltaX: Int16, deltaY: Int16)
    }

    package var kind: Kind
    package var x: Double
    package var y: Double
    package var modifiers: Modifiers
    /// The process the event is delivered to (`kCGEventTargetUnixProcessID`); 0 when unknown.
    package var targetPID: Int32
    /// The WindowServer id of the window receiving the event (CGEvent field 92), when reported.
    /// Finds the clicked window when an AX hit-test fails (Safari).
    package var receiverWindowID: UInt32?
    /// When the tap saw the event, on the monotonic clock (buffers, click age).
    package var uptime: ContinuousClock.Instant
    /// When the tap saw the event, as wall-clock time (stored timestamps).
    package var timestamp: Date
    /// The focus when the tap saw the event. Keys, moves and scrolls belong to this app and window;
    /// clicks are attributed by hit-test.
    package var focus: FocusSnapshot


    package init(
        kind: Kind, x: Double, y: Double, modifiers: Modifiers = [], targetPID: Int32 = 0,
        receiverWindowID: UInt32? = nil, uptime: ContinuousClock.Instant, timestamp: Date,
        focus: FocusSnapshot = .none
    ) {
        self.kind = kind
        self.x = x
        self.y = y
        self.modifiers = modifiers
        self.targetPID = targetPID
        self.receiverWindowID = receiverWindowID
        self.uptime = uptime
        self.timestamp = timestamp
        self.focus = focus
    }
}
