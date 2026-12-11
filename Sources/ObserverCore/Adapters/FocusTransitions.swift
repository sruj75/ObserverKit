/// When a focus refresh emits `app_switch` and `window_focus`, as screenpipe's `emit_focus_state`.
///
/// - `app_switch` when the app name or pid changed.
/// - `window_focus` when the app or the window title changed, and only with Accessibility (the
///   partial-permission rule: without it only `app_switch` is emitted).
/// - Nothing for an app the policy refuses, or without an app name and pid.
///
/// Difference from screenpipe: the last app and title are recorded for refused apps too, so
/// returning from an excluded app emits `app_switch` as the spec requires ("each time the
/// frontmost application changes"); screenpipe keeps the last allowed app and stays silent.
public struct FocusTransitions: Sendable {
    public struct Emits: Sendable, Equatable {
        public var appSwitch: Bool
        public var windowFocus: Bool

        public init(appSwitch: Bool, windowFocus: Bool) {
            self.appSwitch = appSwitch
            self.windowFocus = windowFocus
        }

        public static let none = Emits(appSwitch: false, windowFocus: false)
    }

    private var lastApp: String?
    private var lastPID: Int32?
    private var lastTitle: String?

    public init() {}

    /// Records the focus and returns what to emit. `allowed` is the policy's answer for the app;
    /// `trusted` is whether Accessibility is granted.
    public mutating func update(appName: String?, pid: Int32?, title: String?, allowed: Bool, trusted: Bool) -> Emits {
        let appChanged = appName != lastApp || pid != lastPID
        let titleChanged = title != lastTitle
        lastApp = appName
        lastPID = pid
        lastTitle = title
        guard allowed, appName != nil, pid != nil else { return .none }
        return Emits(appSwitch: appChanged, windowFocus: trusted && (appChanged || titleChanged))
    }
}
