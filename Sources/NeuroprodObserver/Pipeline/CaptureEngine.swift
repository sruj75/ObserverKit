import ApplicationServices
import Foundation
import ObserverCore
import ObserverMac
import os

/// Runs screenpipe's capture loop (`event_driven_capture_loop` and `do_capture`) for the focused
/// display (task 7.2). `CaptureLoop` decides every step; this actor does the I/O: the window text
/// walk, the screenshot, OCR, the JPEG and the frame insert.
///
/// A capture: settle 750 ms after a focused-app change → read the window text (behind `FrameGate`)
/// → hash and dedup → screenshot (one-off for focus, click and visual-change captures and after an
/// app change, else the stream's latest frame) → OCR if the text is empty or thin → recheck the
/// recording gate and `FrameGate` → insert the frame and link its events. Screenpipe takes the
/// screenshot before the walk; tasks.md orders the text first so a deduped capture costs no
/// screenshot. Without Screen Recording frames are stored without a snapshot or OCR.
actor CaptureEngine {
    struct Dependencies: Sendable {
        let reader: WindowTextReader
        let capturer: ScreenCapturer
        let recognizer: TextRecognizer
        let writer: EventWriter
        let gate: FrameGate
        let signals: RecordingSignals
        /// The latest `FocusTracker` snapshot.
        let focus: @Sendable () -> FocusSnapshot
        /// Tells `SystemState` whether ScreenCaptureKit found displays.
        let reportScreenEnumeration: @Sendable (_ displaysFound: Bool) async -> Void
    }

    private let deps: Dependencies
    private var loop = CaptureLoop(now: .now)
    private var task: Task<Void, Never>?
    /// The focused pid when the last screenshot was taken (screenpipe's `last_screenshot_focus_pid`).
    private var lastScreenshotPID: Int32?
    /// Increments per capture and on a timeout, so an abandoned capture can't write.
    private var captureID: UInt64 = 0
    private var enumerationFoundDisplays = true

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "capture")

    init(_ deps: Dependencies) {
        self.deps = deps
    }

    // MARK: Control

    func start() {
        guard task == nil else { return }
        loop = CaptureLoop(now: .now)
        task = Task { await self.runLoop() }
    }

    /// Ends the loop, giving a running capture up to 2 s to finish, and stops the stream.
    func stop() async {
        guard let task else { return }
        self.task = nil
        task.cancel()
        _ = await withDeadline(.seconds(2)) { await task.value }
        await deps.capturer.release()
    }

    func push(_ request: TriggerRequest) {
        loop.push(request)
    }

    /// The recording gate closed: drop pending triggers and stop the stream (screenpipe's
    /// `should_release_on_pause_entry`).
    func gateClosed() async {
        loop.discardPending()
        captureID &+= 1
        await deps.capturer.release()
    }

    /// Unlock, wake or a display change: rebuild the stream and its filter on the next capture.
    func streamInvalidated() async {
        await deps.capturer.invalidate()
    }

    // MARK: Loop

    private func runLoop() async {
        while !Task.isCancelled {
            if loop.isQueueEmpty {
                try? await Task.sleep(for: CaptureScheduler.pollInterval)
            }
            guard !Task.isCancelled else { break }
            guard deps.signals.isRecording else {
                loop.discardPending()
                continue
            }
            await pass()
        }
    }

    private func pass() async {
        var step = loop.next(now: .now, lastKeyDownAt: deps.signals.lastKeyDownAt, canProbe: ScreenCapturer.hasPermission)
        if step == .visualCheck {
            step = await visualCheck()
        }
        switch step {
        case .none, .visualCheck:
            return
        case .link(let tokens, let frameID):
            link(tokens, frameID)
        case .capture(let request):
            await run(request)
        }
    }

    /// Compares the stream's latest frame (a one-off screenshot when it has none) of the last
    /// captured display, within `VisualChangeProbe.probeTimeout`.
    private func visualCheck() async -> CaptureLoop.Step {
        let capturer = deps.capturer
        let display = await capturer.currentDisplay ?? ScreenCapturer.display(for: nil)
        let frame: CapturedFrame? = if let display {
            await withDeadline(VisualChangeProbe.probeTimeout) { try await capturer.latestFrame(display: display) }
        } else {
            nil
        }
        let now = ContinuousClock.now
        if let frame, let step = frame.withBGRA({ loop.visualCheck($0, now: now) }) {
            return step
        }
        return loop.visualCheck(nil, now: now)
    }

    private func run(_ request: TriggerRequest) async {
        captureID &+= 1
        let id = captureID
        let outcome = await withDeadline(CaptureLoop.operationTimeout) { await self.capture(request, id: id) }
        if outcome == nil {
            Self.logger.warning("capture timed out (trigger \(request.trigger.rawValue, privacy: .public))")
            captureID &+= 1
        }
        let finish = loop.finish(outcome ?? .failed, tokens: request.tokens, now: .now)
        if case .link(let tokens, let frameID)? = finish.link {
            link(tokens, frameID)
        }
        if let backoff = finish.backoff {
            try? await Task.sleep(for: backoff)
        }
    }

    private func link(_ tokens: [UUID], _ frameID: Int64) {
        let writer = deps.writer
        Task {
            do {
                try await writer.link(tokens: tokens, toFrame: frameID)
            } catch {
                Self.logger.error("linking events to frame \(frameID) failed: \(error, privacy: .public)")
            }
        }
    }

    // MARK: Capture

    private func capture(_ request: TriggerRequest, id: UInt64) async -> CaptureLoop.Outcome {
        let screenshots = ScreenCapturer.hasPermission
        let pidChanged = deps.focus().pid != lastScreenshotPID
        if screenshots, pidChanged {
            // Screenpipe's `CONTEXT_CAPTURE_SETTLE`: let the new app draw.
            try? await Task.sleep(for: CaptureScheduler.contextCaptureSettle)
        }
        let focus = deps.focus()
        guard let pid = focus.pid, let appName = focus.appName else { return .discarded }

        // Window text, behind the frame gate (excluded apps and private windows are never walked).
        var window: WindowText?
        if AXIsProcessTrusted() {
            let gate = deps.gate
            switch await deps.reader.read(pid: pid, appName: appName, gate: { gate.allows($0) }) {
            case .text(let text): window = text
            case .skipped: return .discarded
            case .notFound: guard await deps.gate.allows(focus.privacyTarget) else { return .discarded }
            }
        } else {
            guard await deps.gate.allows(focus.privacyTarget) else { return .discarded }
        }
        let accessibilityText = window?.text.isEmpty == false ? window?.text : nil

        guard loop.shouldStore(hash: accessibilityText.map(ContentHash.of), trigger: request.trigger, now: .now) else {
            return .deduped
        }

        // Screenshot of the focused window's display.
        let display = ScreenCapturer.display(for: window?.windowFrame)
        var frame: CapturedFrame?
        if screenshots, let display {
            do {
                frame = request.trigger.needsFreshPixels || pidChanged
                    ? try await deps.capturer.freshFrame(display: display)
                    : try await deps.capturer.latestFrame(display: display)
                await reportEnumeration(found: true)
            } catch ScreenCaptureError.noDisplays {
                await reportEnumeration(found: false)
                return .failed
            } catch {
                Self.logger.error("screenshot failed: \(String(describing: error), privacy: .public)")
                return .failed
            }
            let sequence = deps.capturer.deliverySequence
            let now = ContinuousClock.now
            let rebuild = frame?.withBGRA { loop.screenshotTaken($0, display: display, sequence: sequence, now: now) }
                ?? loop.screenshotTaken(nil, display: display, sequence: sequence, now: now)
            if rebuild {
                Self.logger.warning("screen stream frozen; rebuilding it")
                await deps.capturer.invalidate()
            }
            lastScreenshotPID = deps.focus().pid
        }

        // OCR when the window text is empty or thin.
        var ocr: String?
        if let frame, FrameContent.needsOCR(
            accessibilityText: accessibilityText, nodes: window?.nodes ?? [],
            windowTitle: window?.windowTitle ?? focus.windowTitle, browserURL: window?.browserURL) {
            ocr = await deps.recognizer.recognize(frame, window: window?.windowFrame)
        }
        let content = FrameContent.compose(accessibility: accessibilityText, ocr: ocr)
        let jpeg: Data? = if let frame {
            await Task.detached(priority: .utility) { frame.cgImage().flatMap { JPEGEncoder.encode($0) } }.value
        } else {
            nil
        }

        // The gate again, just before writing: paused, abandoned, or privacy changed meanwhile.
        let captured = window?.privacyTarget ?? focus.privacyTarget
        guard id == captureID, deps.signals.isRecording, await deps.gate.allows(captured) else { return .discarded }
        let current = deps.focus()
        if current.pid != captured.pid || current.windowTitle != captured.windowTitle {
            guard await deps.gate.allows(current.privacyTarget) else { return .discarded }
        }
        guard id == captureID, deps.signals.isRecording else { return .discarded }

        let record = FrameRecord(
            timestamp: frame?.capturedAt ?? Date(),
            displayID: display ?? 0,
            appName: window?.appName ?? appName,
            windowName: window?.windowTitle ?? focus.windowTitle,
            browserURL: window?.browserURL,
            focused: true,
            accessibilityText: content.accessibilityText,
            fullText: content.fullText,
            textSource: content.textSource,
            captureTrigger: request.trigger,
            contentHash: content.contentHash)
        do {
            let frameID = try await deps.writer.insertFrame(record, jpeg: jpeg, tokens: request.tokens)
            Self.logger.info("frame \(frameID) stored: \(request.trigger.rawValue, privacy: .public), text \(content.textSource?.rawValue ?? "none", privacy: .public), snapshot \(jpeg != nil)")
            return .stored(frameID: frameID, contentHash: content.contentHash)
        } catch {
            Self.logger.error("frame insert failed: \(error, privacy: .public)")
            return .failed
        }
    }

    private func reportEnumeration(found: Bool) async {
        guard found != enumerationFoundDisplays else { return }
        enumerationFoundDisplays = found
        await deps.reportScreenEnumeration(found)
    }
}
