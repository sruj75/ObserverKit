import AppKit
import ObserverCore
import ObserverMac
import os

/// The recorder: create one, `start()` it, and `shutdown()` it before the host app quits.
///
/// - `start()` starts system state and the capture loop. UI event recording (focus tracking, the
///   clipboard poll, the event tap) starts only with Accessibility: without it no event can be
///   attributed to an app or window. It starts when `SystemState`'s 3 s re-check reports
///   Accessibility granted. The event tap also needs Input Monitoring and is created again when the
///   re-check reports it; without it focus and clipboard events are still recorded.
/// - `shutdown()` stops input observation (tap, focus observers, clipboard poll, system
///   notifications), drains what they already delivered, writes the open typing burst, stops the
///   capture loop, and flushes `EventWriter` last.
/// - `status` is rebuilt whenever something it reports may have changed: on pause and option
///   changes, on a permission change, and on every 3 s re-check, which also asks the running
///   browsers (off the main thread, never prompting) and reads the Screen Recording relaunch flag.
///   `onStatusChange` is called on the main actor only when it differs from the last status
///   announced.
@MainActor
public final class Observer {
    /// `~/Library/Application Support/NeuroprodObserver`: the folder holding `db.sqlite` and the
    /// screenshots. Readable before any observer exists.
    public nonisolated static var dataDirectory: URL { AppDatabase.defaultDirectory }

    public private(set) var status: ObserverStatus
    /// Called on the main actor with the new status, only when it changed.
    public var onStatusChange: ((ObserverStatus) -> Void)?

    private var settings: ObserverSettings
    private let defaults: UserDefaults
    private let policy: PrivacyPolicy
    private let systemState: SystemState
    private let writer: EventWriter
    /// Shared by the frame gate, the screen capturer and the browser-check request, so a grant
    /// given on request is used by the next capture.
    private let browserProbe: BrowserPrivacyProbe
    private let recorder: Recorder
    private let captureLoop: MacCaptureLoop
    private let focusTracker: FocusTracker
    /// What the tap and the clipboard monitor deliver; the Recorder publishes it.
    private let demand: InputDemandSignal
    /// Written by the tap, read by the capture loop.
    private let typing = TypingSignal()
    private let clipboard: ClipboardMonitor
    private var tap: InputTap?
    private var tapTask: Task<Void, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var accessibilityGranted: Bool
    private var browserCheck: BrowserCheckState = .noBrowserRunning
    private var announcer: StatusAnnouncer
    private var started = false
    private var recordingInputs = false
    private var requestingBrowserCheck = false
    /// The 3 s re-check's browser query is still running; the next tick skips its own.
    private var periodicBrowserQueryRunning = false
    /// Browser queries started, and the newest one applied, so a slow query never overwrites a
    /// newer answer.
    private var browserQueriesStarted: UInt64 = 0
    private var browserQueryApplied: UInt64 = 0
    private var stopping = false

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "observer")

    /// Opens or creates `db.sqlite` in `dataDirectory` and applies pending migrations; throws only
    /// when that fails. Pause and the recording options are read from `defaults`, as is
    /// `excludedApps`. Missing permissions don't make it fail.
    public init(dataDirectory: URL = Observer.dataDirectory, defaults: UserDefaults = .standard) throws {
        let settings = ObserverSettings.load(from: defaults)
        self.settings = settings
        self.defaults = defaults
        let policy = PrivacyPolicy(excludedApps: settings.excludedApps)
        self.policy = policy
        let systemState = SystemState(defaults: defaults)
        self.systemState = systemState
        accessibilityGranted = systemState.permissions.accessibility

        let database = try AppDatabase.open(in: dataDirectory)
        let writer = EventWriter(database: database, snapshots: SnapshotStore(in: dataDirectory))
        self.writer = writer
        let browserProbe = BrowserPrivacyProbe()
        self.browserProbe = browserProbe
        let focusTracker = FocusTracker(policy: policy)
        self.focusTracker = focusTracker
        let focus: @Sendable () -> FocusSnapshot = { focusTracker.current }
        let core = RecorderCore(settings: settings.recorder, userPaused: settings.userPaused,
                                systemSuspended: systemState.isSuspended, now: Date())
        let demand = InputDemandSignal(core.inputDemand)
        self.demand = demand
        let clipboard = ClipboardMonitor(policy: policy, demand: demand, focus: focus)
        self.clipboard = clipboard
        let signals = RecordingSignals(isRecording: core.isRecording)
        let captureIO = MacCaptureIO(.init(
            reader: WindowTextReader(policy: policy),
            capturer: ScreenCapturer(policy: policy, probe: browserProbe),
            recognizer: TextRecognizer(),
            writer: writer,
            gate: FrameGate(policy: policy, probe: browserProbe),
            signals: signals,
            focus: focus,
            reportScreenEnumeration: { found in
                await MainActor.run { systemState.reportScreenEnumeration(displaysFound: found) }
            }))
        captureLoop = MacCaptureLoop(io: captureIO, typing: typing, clock: ContinuousClock())
        recorder = Recorder(core: core, signals: signals, demand: demand, writer: writer, captureLoop: captureLoop,
                            attributor: ClickAttributor(policy: policy), clipboard: clipboard)

        let initial = Self.state(settings: settings, systemState: systemState, browserCheck: .noBrowserRunning)
        announcer = StatusAnnouncer(initial: initial)
        status = ObserverStatus(initial)
    }

    /// Starts recording with whatever permissions are granted, unless paused. A second call does
    /// nothing.
    public func start() {
        guard !started, !stopping else { return }
        started = true
        systemState.onPermissionCheck = { [weak self] in self?.periodicRefresh() }
        systemState.start()
        Task { await refreshStatus() }
        let captureLoop = captureLoop
        Task { await captureLoop.start() }
        tasks.append(Task { [weak self, systemState] in
            for await event in systemState.events {
                await self?.handle(event)
            }
        })
        if accessibilityGranted {
            startRecordingInputs()
        } else {
            Self.logger.error("Accessibility not granted; UI event recording waits for it")
        }
        Self.logger.info("started; permissions \(String(describing: self.systemState.permissions), privacy: .public)")
    }

    /// Stops input observation before flushing, so nothing is lost or left installed. Calls after
    /// the first return at once.
    public func shutdown() async {
        guard !stopping else { return }
        stopping = true
        tap?.stop()
        focusTracker.stop()
        clipboard.stop()
        systemState.stop()
        // The streams have ended; let the consumers finish what was already delivered.
        await tapTask?.value
        for task in tasks { await task.value }
        await recorder.shutdown()
        await captureLoop.stop()
        await writer.shutdown()
        Self.logger.info("stopped")
    }

    /// Stops or resumes recording at once. Persisted, so a new observer starts paused.
    public func setPaused(_ paused: Bool) async {
        settings.userPaused = paused
        settings.save(to: defaults)
        await recorder.setUserPaused(paused)
        announce()
    }

    /// Applies to activity after the call and is persisted.
    public func setRecordingOptions(_ options: RecordingOptions) async {
        settings.recorder = options.recorderSettings
        settings.save(to: defaults)
        await recorder.setOptions(settings.recorder)
        announce()
    }

    /// Returns at once and does nothing for a granted permission, or after `shutdown()`.
    ///
    /// - Accessibility, Input Monitoring, Screen Recording: shows the macOS prompt the first time,
    ///   and opens the permission's System Settings pane after that.
    /// - The browser check: asks macOS for Automation permission for each running Chrome-based
    ///   browser that hasn't granted it, then announces the new status. A browser denied earlier
    ///   shows no prompt, so the Automation pane opens instead.
    public func requestPermission(_ permission: Permission) {
        guard !stopping else { return }
        switch permission.inner {
        case .system(let system):
            // The status can lag a grant by up to 3 s (longer during the reporter's grace).
            systemState.refreshPermissions()
            announce()
            switch status[permission] {
            case .granted, .needsRelaunch: return
            case .notGranted, .unavailable: systemState.request(system)
            }
        case .browserCheck:
            // Decided on a fresh browser query: the status may predate a browser's launch.
            Task { await requestBrowserCheck() }
        }
    }

    // MARK: Inputs

    /// Focus tracking, the clipboard poll and the event tap, once Accessibility is granted.
    private func startRecordingInputs() {
        guard !recordingInputs, !stopping else { return }
        recordingInputs = true
        focusTracker.start()
        clipboard.start()
        startTapIfPossible()
        let (recorder, focusTracker, clipboard) = (recorder, focusTracker, clipboard)
        tasks.append(Task {
            for await change in focusTracker.changes {
                await recorder.consume(change)
            }
        })
        tasks.append(Task {
            for await capture in clipboard.captures {
                await recorder.consume(capture)
            }
        })
    }

    /// Creates the event tap; success is what tells `SystemState` Input Monitoring is granted.
    private func startTapIfPossible() {
        guard tap == nil, !stopping else { return }
        let focusTracker = focusTracker
        let tap = InputTap(demand: demand, typing: typing, policy: policy) { focusTracker.current }
        let created = tap.start()
        systemState.reportInputTap(created: created)
        guard created else {
            tap.stop()
            Self.logger.notice("event tap not created; waiting for Input Monitoring")
            return
        }
        self.tap = tap
        let recorder = recorder
        tapTask = Task.detached {
            for await input in tap.inputs {
                await recorder.consume(input)
            }
        }
    }

    // MARK: System events

    private func handle(_ event: SystemEvent) async {
        switch event {
        case .suspendedChanged(let suspended):
            await recorder.setSystemSuspended(suspended)
        case .streamInvalidated:
            await captureLoop.streamInvalidated()
        case .permissionsChanged(let permissions):
            Self.logger.info("permissions \(String(describing: permissions), privacy: .public)")
            if permissions.accessibility && !recordingInputs {
                startRecordingInputs()
            } else if permissions.accessibility && !accessibilityGranted {
                // Granted again after a revoke: re-attach focus observation.
                focusTracker.accessibilityChanged()
            }
            if recordingInputs && permissions.inputMonitoring && tap == nil {
                startTapIfPossible()
            }
            accessibilityGranted = permissions.accessibility
            announce()
        }
    }

    // MARK: Status

    /// Builds the status and announces it if it changed.
    private func announce() {
        let state = Self.state(settings: settings, systemState: systemState, browserCheck: browserCheck)
        guard announcer.update(state) else { return }
        status = ObserverStatus(state)
        onStatusChange?(status)
    }

    /// The 3 s re-check: the relaunch flag at once, then the browsers.
    private func periodicRefresh() {
        guard !stopping else { return }
        announce()
        guard !periodicBrowserQueryRunning else { return }
        periodicBrowserQueryRunning = true
        Task {
            await refreshStatus()
            periodicBrowserQueryRunning = false
        }
    }

    /// Queries the running browsers off the main thread (never prompting), then announces.
    private func refreshStatus() async {
        browserQueriesStarted += 1
        let query = browserQueriesStarted
        let state = await Self.browserCheck(browserProbe)
        guard query > browserQueryApplied, !stopping else { return }
        browserQueryApplied = query
        browserCheck = state
        announce()
    }

    private func requestBrowserCheck() async {
        guard !requestingBrowserCheck, !stopping else { return }
        requestingBrowserCheck = true
        defer { requestingBrowserCheck = false }
        let probe = browserProbe
        if case .needsPermission(let bundleIDs) = await Self.browserCheck(probe) {
            var deniedEarlier = false
            for bundleID in bundleIDs {
                if await probe.requestPermission(bundleID: bundleID) == .deniedEarlier { deniedEarlier = true }
            }
            if deniedEarlier {
                NSWorkspace.shared.open(ObserverCore.Permission.automationSettingsURL)
            }
        }
        await refreshStatus()
    }

    /// Talks to each running browser, so it runs off the main thread.
    private nonisolated static func browserCheck(_ probe: BrowserPrivacyProbe) async -> BrowserCheckState {
        await Task.detached { BrowserCheckState(browsers: probe.runningBrowsers()) }.value
    }

    private static func state(
        settings: ObserverSettings, systemState: SystemState, browserCheck: BrowserCheckState
    ) -> ObserverState {
        ObserverState(
            paused: settings.userPaused, settings: settings.recorder, permissions: systemState.permissions,
            screenRecordingNeedsRelaunch: systemState.screenRecordingNeedsRelaunch, browserCheck: browserCheck)
    }
}
