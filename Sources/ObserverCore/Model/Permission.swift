import Foundation

/// The macOS permissions the observer uses.
public enum Permission: String, Sendable, CaseIterable {
    case accessibility
    case inputMonitoring
    case screenRecording

    /// The Privacy & Security pane in System Settings.
    public var settingsURL: URL {
        let pane = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    /// The name System Settings uses.
    public var displayName: String {
        switch self {
        case .accessibility: "Accessibility"
        case .inputMonitoring: "Input Monitoring"
        case .screenRecording: "Screen Recording"
        }
    }

    /// The Automation pane, for the browser private-window check.
    public static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}

public struct PermissionStatus: Sendable, Equatable {
    public var accessibility: Bool
    public var inputMonitoring: Bool
    public var screenRecording: Bool

    public init(accessibility: Bool, inputMonitoring: Bool, screenRecording: Bool) {
        self.accessibility = accessibility
        self.inputMonitoring = inputMonitoring
        self.screenRecording = screenRecording
    }

    public subscript(permission: Permission) -> Bool {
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
