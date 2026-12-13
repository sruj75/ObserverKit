/// When a focus refresh emits `app_switch` and `window_focus`.
///
/// - `app_switch` when the app name or pid changed.
/// - `window_focus` when the app or the window title changed, and only with Accessibility (the
///   partial-permission rule: without it only `app_switch` is emitted).
/// - Nothing for an app the policy refuses, or without an app name and pid.
///
/// The last app and title are recorded for refused apps too, so returning from an excluded app
/// emits `app_switch`.
package struct FocusTransitions: Sendable {
    package struct Emits: Sendable, Equatable {
        package var appSwitch: Bool
        package var windowFocus: Bool

        package init(appSwitch: Bool, windowFocus: Bool) {
            self.appSwitch = appSwitch
            self.windowFocus = windowFocus
        }

        package static let none = Emits(appSwitch: false, windowFocus: false)
    }

    private var lastApp: String?
    private var lastPID: Int32?
    private var lastTitle: String?

    package init() {}

    /// Records the focus and returns what to emit. `allowed` is the policy's answer for the app;
    /// `trusted` is whether Accessibility is granted.
    package mutating func update(appName: String?, pid: Int32?, title: String?, allowed: Bool, trusted: Bool) -> Emits {
        let appChanged = appName != lastApp || pid != lastPID
        let titleChanged = title != lastTitle
        lastApp = appName
        lastPID = pid
        lastTitle = title
        guard allowed, appName != nil, pid != nil else { return .none }
        return Emits(appSwitch: appChanged, windowFocus: trusted && (appChanged || titleChanged))
    }
}
