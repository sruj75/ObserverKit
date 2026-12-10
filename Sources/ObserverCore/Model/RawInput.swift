import Foundation

/// One input event copied out of the event tap, before any interpretation.
///
/// The tap callback fills it from the `CGEvent` and the current `FocusSnapshot` and hands it on
/// without blocking. Coordinates are
/// global screen points with the origin at the top-left of the primary display, as `CGEvent`
/// reports them. Plain values only, so `ObserverCore` stays free of CoreGraphics.
public struct RawInput: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        /// Left (`button` 0) or right (`button` 1) mouse-down, the only clicks screenpipe records.
        case mouseDown(button: Int, clickCount: Int)
        /// Mouse moved, or dragged with a button held.
        case mouseMoved
        /// `characters` is the event's unicode string (`CGEvent.keyboardGetUnicodeString`).
        case keyDown(keyCode: UInt16, characters: String)
        /// Line deltas (`scrollWheelEventDeltaAxis2` / `Axis1`), as screenpipe reads them.
        case scroll(deltaX: Int16, deltaY: Int16)
    }

    public var kind: Kind
    public var x: Double
    public var y: Double
    public var modifiers: Modifiers
    /// The process the event is delivered to (`kCGEventTargetUnixProcessID`); 0 when unknown.
    public var targetPID: Int32
    /// The WindowServer id of the window receiving the event (CGEvent field 92), when reported.
    /// Screenpipe uses it to find the clicked window when an AX hit-test fails (Safari).
    public var receiverWindowID: UInt32?
    /// When the tap saw the event, on the monotonic clock (buffers, click age).
    public var uptime: ContinuousClock.Instant
    /// When the tap saw the event, as wall-clock time (stored timestamps).
    public var timestamp: Date
    /// The focus when the tap saw the event (screenpipe reads `current_focus` in the callback).
    /// Keys, moves and scrolls belong to this app and window; clicks are attributed by hit-test.
    public var focus: FocusSnapshot


    public init(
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
