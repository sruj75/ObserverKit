// What the menu bar shows (task 8.1). `MenuBarController` renders these; the choices live here.

/// The menu bar icon's state.
///
/// Paused wins over a missing permission: pausing is the user's own choice, and the permission
/// rows still show what is missing.
public enum RecordingIndicator: Sendable, Equatable {
    case recording
    case paused
    case missingPermission

    public init(userPaused: Bool, permissions: PermissionStatus) {
        if userPaused {
            self = .paused
        } else if Permission.allCases.contains(where: { !permissions[$0] }) {
            self = .missingPermission
        } else {
            self = .recording
        }
    }
}

/// A permission row's state.
public enum PermissionRowState: Sendable, Equatable {
    case granted
    case notGranted
    /// Screen Recording is granted, but ScreenCaptureKit finds no displays until the app restarts
    /// (design "Risks": the grant may only take effect after relaunch).
    case relaunchToApply

    /// `screenRecordingNeedsRelaunch` applies to the Screen Recording row only.
    public init(_ permission: Permission, permissions: PermissionStatus, screenRecordingNeedsRelaunch: Bool) {
        if permission == .screenRecording && screenRecordingNeedsRelaunch {
            self = .relaunchToApply
        } else {
            self = permissions[permission] ? .granted : .notGranted
        }
    }
}

/// The "Private-window check for Chrome-based browsers" row's state, from the running queryable
/// browsers and whether each has granted Automation permission.
public enum BrowserCheckState: Sendable, Equatable {
    /// No Chrome-based browser is running, so macOS can't be asked (the target must be running).
    case noBrowserRunning
    case allowed
    /// At least one running browser has not granted permission; these are the ones to ask.
    case needsPermission(bundleIDs: [String])

    public init(browsers: [(browser: BrowserAutomationTarget, granted: Bool)]) {
        let missing = browsers.filter { !$0.granted }.map(\.browser.bundleID)
        if browsers.isEmpty {
            self = .noBrowserRunning
        } else if missing.isEmpty {
            self = .allowed
        } else {
            self = .needsPermission(bundleIDs: missing)
        }
    }
}
