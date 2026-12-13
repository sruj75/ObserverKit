import Testing
@testable import ObserverCore

@Suite struct ObserverStateTests {
    private func state(
        paused: Bool = false, permissions: PermissionStatus = PermissionStatus(accessibility: false, inputMonitoring: false, screenRecording: false),
        needsRelaunch: Bool = false, browserCheck: BrowserCheckState = .noBrowserRunning
    ) -> ObserverState {
        ObserverState(paused: paused, settings: RecorderSettings(), permissions: permissions,
                      screenRecordingNeedsRelaunch: needsRelaunch, browserCheck: browserCheck)
    }

    // MARK: Building

    @Test func systemPermissionsFollowTheReportedGrants() {
        let granted = state(permissions: PermissionStatus(accessibility: true, inputMonitoring: false, screenRecording: true))
        #expect(granted.grant(for: .system(.accessibility)) == .granted)
        #expect(granted.grant(for: .system(.inputMonitoring)) == .notGranted)
        #expect(granted.grant(for: .system(.screenRecording)) == .granted)
    }

    @Test func relaunchNeededWinsForScreenRecording() {
        let notReported = state(needsRelaunch: true)
        #expect(notReported.grant(for: .system(.screenRecording)) == .needsRelaunch)
        let reported = state(permissions: PermissionStatus(accessibility: false, inputMonitoring: false, screenRecording: true),
                             needsRelaunch: true)
        #expect(reported.grant(for: .system(.screenRecording)) == .needsRelaunch)
        // Only Screen Recording reads the flag.
        #expect(reported.grant(for: .system(.accessibility)) == .notGranted)
    }

    @Test func browserCheckStates() {
        #expect(state(browserCheck: .allowed).grant(for: .browserCheck) == .granted)
        #expect(state(browserCheck: .needsPermission(bundleIDs: ["com.google.Chrome"])).grant(for: .browserCheck) == .notGranted)
        #expect(state(browserCheck: .noBrowserRunning).grant(for: .browserCheck) == .unavailable)
    }

    // MARK: Announcing

    /// What `update` returns for each state, in order.
    private func announced(_ states: [ObserverState], from initial: ObserverState) -> [Bool] {
        var announcer = StatusAnnouncer(initial: initial)
        return states.map { announcer.update($0) }
    }

    @Test func theInitialStatusIsNotAnnouncedAgain() {
        #expect(announced([state()], from: state()) == [false])
    }

    @Test func aChangeIsAnnouncedOnce() {
        #expect(announced([state(paused: true), state(paused: true)], from: state()) == [true, false])
    }

    @Test func everyFieldCountsAsAChange() {
        var mouseMoves = state()
        mouseMoves.settings.captureMouseMove = true
        let states = [
            state(paused: true),
            state(needsRelaunch: true),
            state(browserCheck: .allowed),
            state(permissions: PermissionStatus(accessibility: true, inputMonitoring: false, screenRecording: false)),
            mouseMoves,
            // Back to the start is a change too.
            state(),
        ]
        #expect(announced(states, from: state()) == Array(repeating: true, count: states.count))
    }
}
