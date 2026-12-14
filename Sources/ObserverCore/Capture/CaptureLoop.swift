import Foundation
import os

private let logger = Logger(subsystem: "com.neuroprod.observer", category: "capture")

/// Runs the capture loop for the focused display: the poll, the visual check and the whole
/// capture sequence. `CaptureDecisions` decides every step, `CaptureIO` does every side effect,
/// and `clock` supplies every sleep and `now`.
///
/// A pass: sleep `CaptureScheduler.pollInterval` when no trigger is buffered; while recording is
/// off, drop pending triggers instead. Otherwise ask `CaptureDecisions.next` for the step: a
/// capture, a visual check (whose frame may request a capture), or a link of debounced events to
/// the last stored frame.
///
/// A capture: settle 750 ms after a focused-app change → read the window text (behind the frame
/// gate) → hash and dedup → screenshot (one-off for focus, click and visual-change captures and
/// after an app change, else the stream's latest frame) → OCR if the text is empty or thin → the
/// JPEG → recheck the recording gate and the frame gate → insert the frame and link its events.
/// The text comes first so a deduped capture costs no screenshot. Without Screen Recording frames
/// are stored without a snapshot or OCR. Every attempt ends in `CaptureDecisions.finish`; a deduped
/// or discarded one links its events to the last stored frame.
///
/// Without Accessibility every capture fails: the focused window, its text and its privacy checks
/// all come from Accessibility.
///
/// A capture past `CaptureDecisions.operationTimeout` is abandoned: `captureID` moves on, and the
/// capture checks it after every await, so it stops at the next one without touching the loop, the
/// stream or the database.
package actor CaptureLoop<IO: CaptureIO, C: Clock> where C.Instant == ContinuousClock.Instant {
    private let io: IO
    private let clock: C
    /// Holds the visual check back while the user types.
    private let typing: TypingSignal
    private var decisions: CaptureDecisions
    private var task: Task<Void, Never>?
    /// Increments per capture, on a timeout, a closed gate and stop, so an abandoned capture stops.
    private var captureID: UInt64 = 0

    package init(io: IO, typing: TypingSignal, clock: C) {
        self.io = io
        self.clock = clock
        self.typing = typing
        decisions = CaptureDecisions(now: clock.now, typing: typing)
    }

    // MARK: Control

    package func start() {
        guard task == nil else { return }
        decisions = CaptureDecisions(now: clock.now, typing: typing)
        task = Task { await self.runLoop() }
    }

    /// Ends the loop, giving a running capture up to 2 s to finish, and stops the stream.
    package func stop() async {
        guard let task else { return }
        self.task = nil
        captureID &+= 1
        task.cancel()
        _ = try? await withDeadline(.seconds(2), clock: clock) { await task.value }
        await io.releaseStream()
    }

    package func push(_ request: TriggerRequest) {
        decisions.push(request)
    }

    /// The recording gate closed: drop pending triggers and stop the stream.
    package func gateClosed() async {
        decisions.discardPending()
        captureID &+= 1
        await io.releaseStream()
    }

    /// Unlock, wake or a display change: rebuild the stream and its filter on the next capture.
    package func streamInvalidated() async {
        await io.rebuildStream()
    }

    // MARK: Loop

    private func runLoop() async {
        while !Task.isCancelled {
            if decisions.isQueueEmpty {
                try? await clock.sleep(for: CaptureScheduler.pollInterval)
            }
            guard !Task.isCancelled else { break }
            guard io.isRecording else {
                decisions.discardPending()
                continue
            }
            await pass()
        }
    }

    /// One pass of the loop; the tests run it directly.
    func pass() async {
        // Visual checks need Screen Recording, and Accessibility because any capture they trigger
        // fails without it.
        var step = decisions.next(now: clock.now, canProbe: io.canScreenshot && io.canReadWindows)
        if step == .visualCheck {
            step = await visualCheck()
        }
        switch step {
        case .none, .visualCheck:
            return
        case .link(let tokens, let frameID):
            io.link(tokens: tokens, toFrame: frameID)
        case .capture(let request):
            await run(request)
        }
    }

    /// Compares the probe frame within `VisualChangeProbe.probeTimeout`; a failed or late frame
    /// still counts as a check.
    private func visualCheck() async -> CaptureDecisions.Step {
        let io = io
        let shot = (try? await withDeadline(VisualChangeProbe.probeTimeout, clock: clock) { try await io.probeFrame() }) ?? nil
        let now = clock.now
        if let shot, let step = shot.withBGRA({ decisions.visualCheck($0, now: now) }) {
            return step
        }
        return decisions.visualCheck(nil, now: now)
    }

    private func run(_ request: TriggerRequest) async {
        captureID &+= 1
        let id = captureID
        let outcome = try? await withDeadline(CaptureDecisions.operationTimeout, clock: clock) {
            await self.capture(request, id: id)
        }
        if outcome == nil {
            logger.warning("capture timed out (trigger \(request.trigger.rawValue, privacy: .public))")
            captureID &+= 1
        }
        let finish = decisions.finish(outcome ?? .failed, tokens: request.tokens, now: clock.now)
        if case .link(let tokens, let frameID)? = finish.link {
            io.link(tokens: tokens, toFrame: frameID)
        }
        if let backoff = finish.backoff {
            try? await clock.sleep(for: backoff)
        }
    }

    // MARK: Capture

    private func capture(_ request: TriggerRequest, id: UInt64) async -> CaptureDecisions.Outcome {
        guard io.canReadWindows else { return .failed }
        // A visual check that was waiting when the gate closed.
        guard io.isRecording else { return .discarded }
        let screenshots = io.canScreenshot
        let plan = decisions.screenshotPlan(trigger: request.trigger, focusedPID: io.focus().pid)
        if screenshots, plan.settle {
            // Let the new app draw.
            try? await clock.sleep(for: CaptureScheduler.contextCaptureSettle)
            guard id == captureID else { return .failed }
        }
        let focus = io.focus()
        guard let pid = focus.pid, let appName = focus.appName else { return .discarded }

        // Window text, behind the frame gate (excluded apps and private windows are never walked).
        var window: WindowText?
        switch await io.readWindow(pid: pid, appName: appName) {
        case .text(let text): window = text
        case .skipped: return .discarded
        case .notFound: guard await io.allowsFrame(focus.privacyTarget) else { return .discarded }
        }
        guard id == captureID else { return .failed }
        let accessibilityText = window?.text.isEmpty == false ? window?.text : nil

        guard decisions.shouldStore(hash: accessibilityText.map(ContentHash.of), trigger: request.trigger, now: clock.now) else {
            return .deduped
        }

        // Screenshot of the focused window's display.
        let display = io.display(for: window?.windowFrame)
        var shot: IO.Shot?
        if screenshots, let display {
            do {
                // Nil when the window exclusions are unknown: fail closed, the frame is kept
                // without pixels.
                shot = try await io.screenshot(display: display, fresh: plan.fresh)
            } catch {
                return .failed
            }
            guard id == captureID else { return .failed }
            if let shot {
                let focusedPID = io.focus().pid
                let sequence = io.deliverySequence
                let now = clock.now
                let rebuild = shot.withBGRA {
                    decisions.screenshotTaken($0, display: display, focusedPID: focusedPID, sequence: sequence, now: now)
                } ?? decisions.screenshotTaken(nil, display: display, focusedPID: focusedPID, sequence: sequence, now: now)
                if rebuild {
                    logger.warning("screen stream frozen; rebuilding it")
                    await io.rebuildStream()
                }
            }
        }

        // OCR when the window text is empty or thin.
        var ocr: String?
        if let shot, FrameContent.needsOCR(
            accessibilityText: accessibilityText, nodes: window?.nodes ?? [],
            windowTitle: window?.windowTitle ?? focus.windowTitle, browserURL: window?.browserURL) {
            ocr = await io.recognize(shot, window: window?.windowFrame)
            guard id == captureID else { return .failed }
        }
        let content = FrameContent.compose(accessibility: accessibilityText, ocr: ocr)
        let jpeg = await shot?.jpeg()

        // The gate again, just before writing: paused, abandoned, or privacy changed meanwhile,
        // for the captured window and whatever is focused now.
        let captured = window?.privacyTarget ?? focus.privacyTarget
        guard id == captureID, io.isRecording,
              await io.allowsFrame(captured),
              await io.allowsFrame(io.focus().privacyTarget),
              id == captureID, io.isRecording
        else { return id == captureID ? .discarded : .failed }

        let record = FrameRecord(
            timestamp: shot?.capturedAt ?? Date(),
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
            let frameID = try await io.insertFrame(record, jpeg: jpeg, tokens: request.tokens)
            logger.info("frame \(frameID) stored: \(request.trigger.rawValue, privacy: .public), text \(content.textSource?.rawValue ?? "none", privacy: .public), snapshot \(jpeg != nil)")
            return .stored(frameID: frameID, contentHash: content.contentHash)
        } catch {
            logger.error("frame insert failed: \(error, privacy: .public)")
            return .failed
        }
    }
}
