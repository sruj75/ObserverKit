import Foundation
import ObserverCore
import ObserverMac
import os

/// Owns the recording session: runs `RecorderCore` on everything the adapters deliver and carries
/// out what it decides. The decisions live in `RecorderCore`; this actor only keeps the
/// buffer timer and talks to the writer, the capture loop, the clipboard monitor and click
/// attribution, and publishes what the adapters must deliver (`InputDemandSignal`).
actor Recorder {
    private var core: RecorderCore
    private let signals: RecordingSignals
    private let demand: InputDemandSignal
    private let writer: EventWriter
    private let engine: CaptureEngine
    private let attributor: ClickAttributor
    private let clipboard: ClipboardMonitor
    private var timer: Task<Void, Never>?
    private var armedDeadline: ContinuousClock.Instant?

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "recorder")

    init(
        core: RecorderCore, signals: RecordingSignals, demand: InputDemandSignal, writer: EventWriter,
        engine: CaptureEngine, attributor: ClickAttributor, clipboard: ClipboardMonitor
    ) {
        self.core = core
        self.signals = signals
        self.demand = demand
        self.writer = writer
        self.engine = engine
        self.attributor = attributor
        self.clipboard = clipboard
        signals.publish(isRecording: core.isRecording, lastKeyDownAt: core.lastKeyDownAt)
        demand.publish(core.inputDemand)
    }

    // MARK: Inputs

    func consume(_ input: RawInput) async {
        await run(core.input(input))
    }

    func consume(_ change: FocusChange) async {
        switch change {
        case let .appSwitch(name, pid, element, timestamp):
            await run(core.appSwitch(name: name, pid: pid, element: element, timestamp: timestamp))
        case let .windowFocus(app, title, element, timestamp):
            await run(core.windowFocus(app: app, title: title, element: element, timestamp: timestamp))
        }
    }

    func consume(_ capture: ClipboardCapture) async {
        await run(core.clipboard(capture.operation, text: capture.text, focus: capture.focus, timestamp: capture.timestamp))
    }

    private func attributed(_ click: AttributedClick) async {
        await run(core.click(click.input, appName: click.appName, windowTitle: click.windowTitle,
                             element: click.element, browserURL: click.browserURL))
    }

    // MARK: Gate and settings

    func setUserPaused(_ paused: Bool) async {
        await apply(core.setUserPaused(paused, now: Date()))
    }

    func setSystemSuspended(_ suspended: Bool) async {
        await apply(core.setSystemSuspended(suspended, now: Date()))
    }

    /// Replaces the recording options. They apply to the next input; a typing burst open when
    /// typed text is turned off is not written.
    func setOptions(_ settings: RecorderSettings) {
        core.settings = settings
        demand.publish(core.inputDemand)
    }

    /// Writes the open typing burst and scroll gesture. Call on quit, after input stopped.
    func shutdown() async {
        timer?.cancel()
        timer = nil
        await run(core.flushAll())
    }

    private func apply(_ change: GateChange?) async {
        publish()
        switch change {
        case .closed:
            Self.logger.info("recording stopped")
            rearm()
            await engine.gateClosed()
        case .opened(let outputs):
            Self.logger.info("recording started")
            await run(outputs)
        case nil:
            break
        }
    }

    // MARK: Outputs

    private func run(_ outputs: [RecorderOutput]) async {
        publish()
        rearm()
        for output in outputs {
            switch output {
            case .event(let event):
                await writer.append(event)
            case .trigger(let request):
                await engine.push(request)
            case .clipboardRequest(let operation):
                clipboard.request(operation)
            case .attributeClick(let input):
                // Off the actor: attribution waits for the AX queue, and input must keep flowing.
                Task { [attributor] in
                    guard let click = await attributor.attribute(input) else { return }
                    await self.attributed(click)
                }
            }
        }
    }

    private func publish() {
        signals.publish(isRecording: core.isRecording, lastKeyDownAt: core.lastKeyDownAt)
    }

    /// Keeps one timer armed for the earliest buffer deadline.
    private func rearm() {
        let deadline = core.deadline
        guard deadline != armedDeadline else { return }
        timer?.cancel()
        timer = nil
        armedDeadline = deadline
        guard let deadline else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            await self?.timerFired()
        }
    }

    private func timerFired() async {
        armedDeadline = nil
        timer = nil
        await run(core.flushDue(now: .now))
    }
}
