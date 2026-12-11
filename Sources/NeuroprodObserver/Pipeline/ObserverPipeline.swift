import AppKit
import ObserverCore
import ObserverMac
import os

/// Builds the recording pipeline and runs its lifecycle (task 7.3).
///
/// - `start()` starts each subsystem its permission allows. Focus tracking and the clipboard poll
///   need none. The event tap needs Input Monitoring and is created again when `SystemState`'s 3 s
///   re-check reports it granted. Accessibility granted later re-attaches focus observation. Window
///   text and screenshots are checked per capture.
/// - `shutdown()` stops input observation (tap, focus observers, clipboard poll, system
///   notifications), drains what they already delivered, writes the open typing burst, stops the
///   capture loop, and flushes `EventWriter` last.
@MainActor
final class ObserverPipeline {
    let settings: ObserverSettings
    let policy: PrivacyPolicy
    let systemState: SystemState
    let writer: EventWriter
    let recorder: Recorder
    let engine: CaptureEngine
    private let focusTracker: FocusTracker
    private let clipboard: ClipboardMonitor?
    private var tap: InputTap?
    private var tapTask: Task<Void, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var accessibilityGranted: Bool
    private var stopping = false

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "pipeline")

    init(settings: ObserverSettings = .load()) throws {
        self.settings = settings
        let policy = PrivacyPolicy(excludedApps: settings.excludedApps)
        self.policy = policy
        let systemState = SystemState()
        self.systemState = systemState
        accessibilityGranted = systemState.permissions.accessibility

        let writer = EventWriter(database: try AppDatabase.open(), snapshots: SnapshotStore())
        self.writer = writer
        let focusTracker = FocusTracker(policy: policy)
        self.focusTracker = focusTracker
        let focus: @Sendable () -> FocusSnapshot = { focusTracker.current }
        clipboard = settings.recorder.captureClipboard
            ? ClipboardMonitor(policy: policy, readContent: settings.recorder.captureClipboardContent, focus: focus)
            : nil

        let core = RecorderCore(settings: settings.recorder, userPaused: settings.userPaused,
                                systemSuspended: systemState.isSuspended, now: Date())
        let signals = RecordingSignals(isRecording: core.isRecording)
        engine = CaptureEngine(.init(
            reader: WindowTextReader(policy: policy),
            capturer: ScreenCapturer(policy: policy),
            recognizer: TextRecognizer(),
            writer: writer,
            gate: FrameGate(policy: policy, probe: BrowserPrivacyProbe()),
            signals: signals,
            focus: focus,
            reportScreenEnumeration: { found in
                await MainActor.run { systemState.reportScreenEnumeration(displaysFound: found) }
            }))
        recorder = Recorder(core: core, signals: signals, writer: writer, engine: engine,
                            attributor: ClickAttributor(policy: policy), clipboard: clipboard)
    }

    func start() {
        systemState.start()
        focusTracker.start()
        clipboard?.start()
        startTapIfPossible()
        let (engine, recorder, focusTracker) = (engine, recorder, focusTracker)
        Task { await engine.start() }

        tasks.append(Task { [weak self, systemState] in
            for await event in systemState.events {
                await self?.handle(event)
            }
        })
        tasks.append(Task {
            for await change in focusTracker.changes {
                await recorder.consume(change)
            }
        })
        if let clipboard {
            tasks.append(Task {
                for await capture in clipboard.captures {
                    await recorder.consume(capture)
                }
            })
        }
        Self.logger.info("started; permissions \(String(describing: self.systemState.permissions), privacy: .public)")
    }

    /// Stops input observation before flushing, so nothing is lost or left installed.
    func shutdown() async {
        guard !stopping else { return }
        stopping = true
        tap?.stop()
        focusTracker.stop()
        clipboard?.stop()
        systemState.stop()
        // The streams have ended; let the consumers finish what was already delivered.
        await tapTask?.value
        for task in tasks { await task.value }
        await recorder.shutdown()
        await engine.stop()
        await writer.shutdown()
        Self.logger.info("stopped")
    }

    func setUserPaused(_ paused: Bool) async {
        UserDefaults.standard.set(paused, forKey: ObserverSettings.Key.userPaused)
        await recorder.setUserPaused(paused)
    }

    // MARK: System events

    private func handle(_ event: SystemEvent) async {
        switch event {
        case .suspendedChanged(let suspended):
            await recorder.setSystemSuspended(suspended)
        case .streamInvalidated:
            await engine.streamInvalidated()
        case .permissionsChanged(let permissions):
            Self.logger.info("permissions \(String(describing: permissions), privacy: .public)")
            if permissions.inputMonitoring && tap == nil {
                startTapIfPossible()
            }
            if permissions.accessibility && !accessibilityGranted {
                focusTracker.accessibilityChanged()
            }
            accessibilityGranted = permissions.accessibility
        }
    }

    /// Creates the event tap; success is what tells `SystemState` Input Monitoring is granted.
    private func startTapIfPossible() {
        guard tap == nil, !stopping else { return }
        let focusTracker = focusTracker
        let tap = InputTap(captureMouseMove: settings.recorder.captureMouseMove, policy: policy) { focusTracker.current }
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
}
