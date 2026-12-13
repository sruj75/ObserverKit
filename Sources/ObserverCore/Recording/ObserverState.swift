/// How one permission stands, for the status. The control door maps it to its public
/// `PermissionState` one to one.
package enum PermissionGrant: Sendable, Equatable {
    case granted
    case notGranted
    /// Screen Recording is granted, but macOS still finds no displays until the host relaunches.
    case needsRelaunch
    /// The browser private-window check, while no Chrome-based browser is running.
    case unavailable
}

/// Which of the four permissions a grant is about. The browser private-window check is
/// `browserCheck`; the others are the macOS permissions of `Permission`.
package enum StatusPermission: Sendable, Equatable {
    case system(Permission)
    case browserCheck
}

/// Everything the observer's status reports. The observer builds one whenever something it
/// reports may have changed, and `StatusAnnouncer` decides whether to announce it.
package struct ObserverState: Sendable, Equatable {
    package var paused: Bool
    package var settings: RecorderSettings
    package var permissions: PermissionStatus
    package var screenRecordingNeedsRelaunch: Bool
    package var browserCheck: BrowserCheckState

    package init(
        paused: Bool, settings: RecorderSettings, permissions: PermissionStatus,
        screenRecordingNeedsRelaunch: Bool, browserCheck: BrowserCheckState
    ) {
        self.paused = paused
        self.settings = settings
        self.permissions = permissions
        self.screenRecordingNeedsRelaunch = screenRecordingNeedsRelaunch
        self.browserCheck = browserCheck
    }

    /// A relaunch-needed Screen Recording reads `needsRelaunch` whatever the reported grant says.
    /// The browser check is granted only when every running Chrome-based browser allowed it.
    package func grant(for permission: StatusPermission) -> PermissionGrant {
        switch permission {
        case .system(.screenRecording) where screenRecordingNeedsRelaunch:
            .needsRelaunch
        case .system(let system):
            permissions[system] ? .granted : .notGranted
        case .browserCheck:
            switch browserCheck {
            case .allowed: .granted
            case .needsPermission: .notGranted
            case .noBrowserRunning: .unavailable
            }
        }
    }
}

/// Announces a status only when it differs from the last one announced.
package struct StatusAnnouncer: Sendable {
    package private(set) var last: ObserverState

    /// `initial` is the status the host reads before any announcement.
    package init(initial: ObserverState) {
        last = initial
    }

    /// Records `state` and returns whether it must be announced.
    package mutating func update(_ state: ObserverState) -> Bool {
        guard state != last else { return false }
        last = state
        return true
    }
}
