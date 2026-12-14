import ApplicationServices
import Foundation
import ObserverCore
import ObserverMac
import os

/// The capture loop the observer runs, on the system clock.
typealias MacCaptureLoop = CaptureLoop<MacCaptureIO, ContinuousClock>

/// The system side of `CaptureLoop`: the window text walk behind `FrameGate`, ScreenCaptureKit
/// screenshots, OCR and the frame writes. It decides nothing about the capture sequence.
final class MacCaptureIO: CaptureIO {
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

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "capture")

    init(_ deps: Dependencies) {
        self.deps = deps
    }

    var canReadWindows: Bool { AXIsProcessTrusted() }
    var canScreenshot: Bool { ScreenCapturer.hasPermission }
    var isRecording: Bool { deps.signals.isRecording }
    var deliverySequence: UInt64? { deps.capturer.deliverySequence }

    /// The focus snapshot carries the recorder's process name; frames name the app by its
    /// localized name.
    func focus() -> FocusSnapshot {
        var focus = deps.focus()
        if let pid = focus.pid, let name = AppIdentity.name(pid: pid) { focus.appName = name }
        return focus
    }

    func readWindow(pid: Int32, appName: String) async -> WindowTextResult {
        let gate = deps.gate
        return await deps.reader.read(pid: pid, appName: appName, gate: { gate.allowsBlocking($0) })
    }

    func allowsFrame(_ target: PrivacyTarget) async -> Bool {
        await deps.gate.allows(target)
    }

    func display(for windowFrame: ScreenRect?) -> UInt32? {
        ScreenCapturer.display(for: windowFrame)
    }

    func screenshot(display: UInt32, fresh: Bool) async throws -> CapturedFrame? {
        do {
            let frame = fresh
                ? try await deps.capturer.freshFrame(display: display)
                : try await deps.capturer.latestFrame(display: display)
            await deps.reportScreenEnumeration(true)
            return frame
        } catch ScreenCaptureError.noDisplays {
            await deps.reportScreenEnumeration(false)
            throw ScreenCaptureError.noDisplays
        } catch ScreenCaptureError.exclusionUnknown {
            Self.logger.warning("window exclusions unknown; storing the frame without a screenshot")
            return nil
        } catch {
            Self.logger.error("screenshot failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    /// The stream's latest frame of the last captured display (a one-off screenshot when it has
    /// none).
    func probeFrame() async throws -> CapturedFrame? {
        let capturer = deps.capturer
        guard let display = await capturer.currentDisplay ?? ScreenCapturer.display(for: nil) else { return nil }
        return try await capturer.latestFrame(display: display, preview: true)
    }

    func recognize(_ shot: CapturedFrame, window: ScreenRect?) async -> String? {
        await deps.recognizer.recognize(shot, window: window)
    }

    func insertFrame(_ record: FrameRecord, jpeg: Data?, tokens: [UUID]) async throws -> Int64 {
        try await deps.writer.insertFrame(record, jpeg: jpeg, tokens: tokens)
    }

    func link(tokens: [UUID], toFrame frameID: Int64) {
        let writer = deps.writer
        Task {
            do {
                try await writer.link(tokens: tokens, toFrame: frameID)
            } catch {
                Self.logger.error("linking events to frame \(frameID) failed: \(error, privacy: .public)")
            }
        }
    }

    func rebuildStream() async {
        await deps.capturer.invalidate()
    }

    func releaseStream() async {
        await deps.capturer.release()
    }
}
