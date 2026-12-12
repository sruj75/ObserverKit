import AppKit
import ObserverCore
import ObserverMac
import os

/// Builds the recording pipeline and runs its lifecycle (task 7.3).
///
/// - `start()` starts system state and the capture loop. UI event recording (focus tracking, the
///   clipboard poll, the event tap) starts only with Accessibility, as screenpipe's
///   `start_internal`: without it no event can be attributed to an app or window. It starts when
///   `SystemState`'s 3 s re-check reports Accessibility granted. The event tap also needs Input
///   Monitoring and is created again when the re-check reports it; without it focus and clipboard
///   events are still recorded (screenpipe's reduced mode).
/// - `shutdown()` stops input observation (tap, focus observers, clipboard poll, system
///   notifications), drains what they already delivered, writes the open typing burst, stops the
///   capture loop, and flushes `EventWriter` last.
/// - The menu reads its state here and is told through `onStateChange` when pause, "Record typed
///   text" or the permissions change.
@MainActor
final class ObserverPipeline {
    private(set) var settings: ObserverSettings
    let policy: PrivacyPolicy
    let systemState: SystemState
    let database: AppDatabase
    let writer: EventWriter
    /// Shared by the frame gate, the screen capturer and the menu's private-window check row, so a
    /// grant given from the menu is used by the next capture.
    let browserProbe: BrowserPrivacyProbe
    let recorder: Recorder
    let engine: CaptureEngine
    private let focusTracker: FocusTracker
    private let clipboard: ClipboardMonitor?
    private var tap: InputTap?
    private var tapTask: Task<Void, Never>?
    private var tasks: [Task<Void, Never>] = []
    private var accessibilityGranted: Bool
    private var recordingInputs = false
    private var stopping = false
    /// Called after pause, "Record typed text" or the permissions change.
    var onStateChange: (() -> Void)?

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "pipeline")

    init(settings: ObserverSettings = .load()) throws {
        self.settings = settings
        let policy = PrivacyPolicy(excludedApps: settings.excludedApps)
        self.policy = policy
        let systemState = SystemState()
        self.systemState = systemState
        accessibilityGranted = systemState.permissions.accessibility

        let database = try AppDatabase.open()
        self.database = database
        let writer = EventWriter(database: database, snapshots: SnapshotStore())
        self.writer = writer
        let browserProbe = BrowserPrivacyProbe()
        self.browserProbe = browserProbe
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
            capturer: ScreenCapturer(policy: policy, probe: browserProbe),
            recognizer: TextRecognizer(),
            writer: writer,
            gate: FrameGate(policy: policy, probe: browserProbe),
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
        let engine = engine
        Task { await engine.start() }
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

    /// Focus tracking, the clipboard poll and the event tap, once Accessibility is granted.
    private func startRecordingInputs() {
        guard !recordingInputs, !stopping else { return }
        recordingInputs = true
        focusTracker.start()
        clipboard?.start()
        startTapIfPossible()
        let (recorder, focusTracker) = (recorder, focusTracker)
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
        settings.userPaused = paused
        settings.save()
        onStateChange?()
        await recorder.setUserPaused(paused)
    }

    /// Takes effect at the next burst flush: a burst open when it is turned off is not written.
    func setRecordTypedText(_ enabled: Bool) async {
        settings.recorder.recordTypedText = enabled
        settings.save()
        onStateChange?()
        await recorder.setRecordTypedText(enabled)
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
            onStateChange?()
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
