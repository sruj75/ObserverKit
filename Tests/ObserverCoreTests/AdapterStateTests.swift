import Testing
@testable import ObserverCore

/// The app-name list rules shared by the policy, browser, walk and VS Code checks.
@Suite struct AppNameMatchTests {
    @Test func containsAnyIsACaseInsensitiveSubstring() {
        #expect(AppNameMatch.containsAny("1Password 7", of: ["1password"]))
        #expect(AppNameMatch.containsAny("Google Chrome", of: ["chrome"]))
        #expect(!AppNameMatch.containsAny("Safari", of: ["chrome"]))
        #expect(!AppNameMatch.containsAny("Safari", of: []))
    }

    @Test func isNamedTakesTheWholeNameOrTheNameAndASpace() {
        #expect(AppNameMatch.isNamed("Code", anyOf: ["code"]))
        #expect(AppNameMatch.isNamed("Microsoft Edge Helper", anyOf: ["microsoft edge"]))
        #expect(!AppNameMatch.isNamed("Xcode", anyOf: ["code"]))
        #expect(!AppNameMatch.isNamed("Codex", anyOf: ["code"]))
        #expect(!AppNameMatch.isNamed("code-server", anyOf: ["code"]))
    }

    @Test func vsCodeFamilyFallsBackToTheProcessName() {
        #expect(VSCodeRules.isVSCodeLike(appName: "Grok Build", processName: "Cursor"))
        #expect(VSCodeRules.isVSCodeLike(appName: "Code", processName: "Electron"))
        #expect(!VSCodeRules.isVSCodeLike(appName: "Grok Build", processName: nil))
        #expect(!VSCodeRules.isVSCodeLike(appName: "Xcode", processName: "Xcode"))
    }
}

/// `ClipboardMonitor`'s poll watermark (screenpipe's `run_clipboard_poller`).
@Suite struct ClipboardPollWatermarkTests {
    @Test func unchangedCountIsNotRead() {
        var watermark = ClipboardPollWatermark(seed: 5)
        func read(_ count: Int) -> Bool { watermark.shouldRead(changeCount: count, focusAllowed: true) }
        #expect(!read(5))
        #expect(watermark.lastSeen == 5)
    }

    @Test func refusedFocusAdvancesWithoutReading() {
        var watermark = ClipboardPollWatermark(seed: 5)
        func read(_ count: Int, allowed: Bool) -> Bool { watermark.shouldRead(changeCount: count, focusAllowed: allowed) }
        #expect(!read(6, allowed: false))
        #expect(watermark.lastSeen == 6)
        // Not retried once the focus allows it again.
        #expect(!read(6, allowed: true))
    }

    @Test func failedReadIsRetriedOnTheNextTick() {
        var watermark = ClipboardPollWatermark(seed: 5)
        func read(_ count: Int) -> Bool { watermark.shouldRead(changeCount: count, focusAllowed: true) }
        #expect(read(6))
        watermark.didRead(observed: nil)
        #expect(watermark.lastSeen == 5)
        #expect(read(6))
    }

    @Test func readAdvancesToTheObservedCount() {
        var watermark = ClipboardPollWatermark(seed: 5)
        func read(_ count: Int) -> Bool { watermark.shouldRead(changeCount: count, focusAllowed: true) }
        #expect(read(6))
        // The stable read may have seen a later change.
        watermark.didRead(observed: 7)
        #expect(watermark.lastSeen == 7)
        #expect(!read(7))
    }

    @Test func reseedSkipsEarlierChanges() {
        var watermark = ClipboardPollWatermark(seed: 5)
        watermark.reseed(9)
        func read(_ count: Int) -> Bool { watermark.shouldRead(changeCount: count, focusAllowed: true) }
        #expect(!read(9))
    }
}

/// `SystemState`'s permission reporting (screenpipe's `permission_monitor`).
@Suite struct PermissionReporterTests {
    private static let all = PermissionStatus(accessibility: true, inputMonitoring: true, screenRecording: true)
    private static func without(_ permissions: Permission...) -> PermissionStatus {
        var status = all
        for permission in permissions { status[permission] = false }
        return status
    }

    /// A reporter starting with every permission granted, and `update` at `seconds` after start.
    private struct Harness {
        let t0 = ContinuousClock.now
        var reporter = PermissionReporter(initial: PermissionReporterTests.all)

        mutating func update(_ status: PermissionStatus, at seconds: Double) -> PermissionStatus? {
            reporter.update(status, now: t0 + .milliseconds(Int(seconds * 1000)))
        }

        mutating func startGrace(at seconds: Double) {
            reporter.startGrace(now: t0 + .milliseconds(Int(seconds * 1000)))
        }
    }

    @Test func reportsChangesAndNothingWhenUnchanged() {
        var h = Harness()
        func update(_ status: PermissionStatus, at t: Double) -> PermissionStatus? { h.update(status, at: t) }
        #expect(update(Self.all, at: 0) == nil)
        #expect(update(Self.without(.screenRecording), at: 1) == Self.without(.screenRecording))
        #expect(h.reporter.reported == Self.without(.screenRecording))
    }

    @Test func graceHoldsChangesUntilTheFirstUpdateAfterIt() {
        var h = Harness()
        func update(_ status: PermissionStatus, at t: Double) -> PermissionStatus? { h.update(status, at: t) }
        h.startGrace(at: 0)
        #expect(update(Self.without(.accessibility), at: 9.9) == nil)
        #expect(h.reporter.reported == Self.all)
        #expect(update(Self.without(.accessibility), at: 10) == Self.without(.accessibility))
    }

    @Test func aRepeatedLossWithinTheCooldownIsNotReported() {
        var h = Harness()
        func update(_ status: PermissionStatus, at t: Double) -> PermissionStatus? { h.update(status, at: t) }
        #expect(update(Self.without(.inputMonitoring), at: 0) != nil)
        // A restore is always reported.
        #expect(update(Self.all, at: 1) == Self.all)
        #expect(update(Self.without(.inputMonitoring), at: 4.9) == nil)
        #expect(update(Self.without(.inputMonitoring), at: 5) == Self.without(.inputMonitoring))
    }

    @Test func theCooldownIsPerPermission() {
        var h = Harness()
        func update(_ status: PermissionStatus, at t: Double) -> PermissionStatus? { h.update(status, at: t) }
        _ = update(Self.without(.inputMonitoring), at: 0)
        _ = update(Self.all, at: 1)
        // Screen Recording is reported; Input Monitoring is still cooling down.
        #expect(update(Self.without(.inputMonitoring, .screenRecording), at: 2) == Self.without(.screenRecording))
    }
}

/// `FocusTracker`'s emit rule (screenpipe's `emit_focus_state`).
@Suite struct FocusTransitionsTests {
    private typealias Emits = FocusTransitions.Emits

    @Test func firstFocusEmitsBoth() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?, _ title: String?) -> Emits {
            transitions.update(appName: app, pid: pid, title: title, allowed: true, trusted: true)
        }
        #expect(focus("Safari", 10, "Apple") == Emits(appSwitch: true, windowFocus: true))
    }

    @Test func titleChangeEmitsOnlyWindowFocus() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?, _ title: String?) -> Emits {
            transitions.update(appName: app, pid: pid, title: title, allowed: true, trusted: true)
        }
        _ = focus("Safari", 10, "Apple")
        #expect(focus("Safari", 10, "News") == Emits(appSwitch: false, windowFocus: true))
        #expect(focus("Safari", 10, "News") == .none)
    }

    @Test func withoutAccessibilityOnlyAppSwitch() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?) -> Emits {
            transitions.update(appName: app, pid: pid, title: nil, allowed: true, trusted: false)
        }
        #expect(focus("Safari", 10) == Emits(appSwitch: true, windowFocus: false))
        #expect(focus("Safari", 10) == .none)
    }

    @Test func aNewPidOrNameIsAnAppSwitch() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?, _ title: String?) -> Emits {
            transitions.update(appName: app, pid: pid, title: title, allowed: true, trusted: true)
        }
        _ = focus("Safari", 10, "Apple")
        #expect(focus("Safari", 11, "Apple").appSwitch)
        #expect(focus("Safari Beta", 11, "Apple").appSwitch)
    }

    @Test func refusedAppEmitsNothingAndReturningFromItIsAnAppSwitch() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?, _ title: String?, allowed: Bool = true) -> Emits {
            transitions.update(appName: app, pid: pid, title: title, allowed: allowed, trusted: true)
        }
        _ = focus("Safari", 10, "Apple")
        #expect(focus("1Password", 20, nil, allowed: false) == .none)
        // Screenpipe stays silent here; the spec asks for an app_switch on every app change.
        #expect(focus("Safari", 10, "Apple") == Emits(appSwitch: true, windowFocus: true))
    }

    @Test func noNameOrPidEmitsNothing() {
        var transitions = FocusTransitions()
        func focus(_ app: String?, _ pid: Int32?) -> Emits {
            transitions.update(appName: app, pid: pid, title: nil, allowed: true, trusted: true)
        }
        #expect(focus(nil, 10) == .none)
        #expect(focus("Safari", nil) == .none)
    }
}
