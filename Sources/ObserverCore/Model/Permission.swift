import Foundation

/// The macOS permissions the observer uses.
package enum Permission: String, Sendable, CaseIterable {
    case accessibility
    case inputMonitoring
    case screenRecording

    /// The Privacy & Security pane in System Settings.
    package var settingsURL: URL {
        let pane = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    /// The Automation pane, for the browser private-window check.
    package static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}

package struct PermissionStatus: Sendable, Equatable {
    package var accessibility: Bool
    package var inputMonitoring: Bool
    package var screenRecording: Bool

    package init(accessibility: Bool, inputMonitoring: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.inputMonitoring = inputMonitoring
        self.screenRecording = screenRecording
    }

    package subscript(permission: Permission) -> Bool {
        get {
            switch permission {
            case .accessibility: accessibility
            case .inputMonitoring: inputMonitoring
            case .screenRecording: screenRecording
            }
        }
        set {
            switch permission {
            case .accessibility: accessibility = newValue
            case .inputMonitoring: inputMonitoring = newValue
            case .screenRecording: screenRecording = newValue
            }
        }
    }
}
