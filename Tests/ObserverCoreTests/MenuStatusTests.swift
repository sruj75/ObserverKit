import Testing
@testable import ObserverCore

/// The menu bar's icon and row states (task 8.1).
@Suite struct MenuStatusTests {
    static let allGranted = PermissionStatus(accessibility: true, inputMonitoring: true, screenRecording: true)

    @Test func allGrantedAndRunningIsRecording() {
        #expect(RecordingIndicator(userPaused: false, permissions: Self.allGranted) == .recording)
    }

    @Test(arguments: Permission.allCases)
    func anyMissingPermissionShowsTheWarning(_ permission: Permission) {
        var permissions = Self.allGranted
        permissions[permission] = false
        #expect(RecordingIndicator(userPaused: false, permissions: permissions) == .missingPermission)
    }

    @Test func pausedWinsOverAMissingPermission() {
        let none = PermissionStatus(accessibility: false, inputMonitoring: false, screenRecording: false)
        #expect(RecordingIndicator(userPaused: true, permissions: none) == .paused)
        #expect(RecordingIndicator(userPaused: true, permissions: Self.allGranted) == .paused)
    }

    @Test func permissionRows() {
        var permissions = Self.allGranted
        permissions.screenRecording = false
        func row(_ permission: Permission, relaunch: Bool = false) -> PermissionRowState {
            PermissionRowState(permission, permissions: permissions, screenRecordingNeedsRelaunch: relaunch)
        }
        #expect(row(.accessibility) == .granted)
        #expect(row(.screenRecording) == .notGranted)
        // The reported status says lost while the enumeration finds no displays; relaunch is the fix.
        #expect(row(.screenRecording, relaunch: true) == .relaunchToApply)
        #expect(row(.accessibility, relaunch: true) == .granted)
    }

    @Test func browserCheckRow() {
        let chrome = BrowserAutomationTarget.all.first { $0.bundleID == "com.google.Chrome" }!
        let brave = BrowserAutomationTarget.all.first { $0.bundleID == "com.brave.Browser" }!
        #expect(BrowserCheckState(browsers: []) == .noBrowserRunning)
        #expect(BrowserCheckState(browsers: [(chrome, true)]) == .allowed)
        #expect(BrowserCheckState(browsers: [(chrome, true), (brave, false)])
            == .needsPermission(bundleIDs: ["com.brave.Browser"]))
    }
}
