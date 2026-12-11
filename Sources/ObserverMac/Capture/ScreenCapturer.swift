import AppKit
import CoreMedia
import ObserverCore
import os
@preconcurrency import ScreenCaptureKit

public enum ScreenCaptureError: Error, Sendable {
    /// ScreenCaptureKit listed no displays at all, after its retries. With Screen Recording
    /// preflight granted, this means the grant isn't effective (screenpipe's `report_screen_enumeration`).
    case noDisplays
    case displayNotFound(CGDirectDisplayID)
    case noFrame
    case timedOut(String)
}

/// Screenshots of one display from a persistent ScreenCaptureKit stream, with one-off screenshots
/// where pixels must be current.
///
/// Ported from screenpipe's macOS 14+ stream (`screenshot_privacy/stream.rs`) and its `sck-rs`
/// capture paths, whose exclusion model we use:
/// - Content: the whole display minus the observer and every running excluded app, filtered at
///   the source; the menu bar included on 14.2+.
/// - Config: native pixel size, BGRA, no cursor or click highlights, scaled to fit, 2 fps.
/// - The stream keeps the latest complete frame. An idle callback (static screen) keeps it; any
///   other status clears it. `deliverySequence` counts every callback, idle ones included, for
///   `StreamLivenessWatch`.
/// - `latestFrame` returns the stream's frame, waiting up to 3 s for the first one, and falls back
///   to a one-off screenshot when the stream fails or stays empty (`capture_monitor_async`,
///   `wait_for_frame`).
/// - `freshFrame` is always a one-off `SCScreenshotManager` screenshot with the same filter
///   (`capture_image_fresh_scaled_excluding`).
/// - The stream is recreated, never updated, when the display or the excluded set changes, and
///   after it stops with an error. `release()` stops it; `invalidate()` also drops the cached
///   filter (display reconfiguration).
///
/// Guarantee: the observer's and the excluded apps' windows are never drawn into any frame. It
/// does not judge the focused window: private windows are refused by `FrameGate` before storage.
public actor ScreenCapturer {
    /// Screenpipe's `DEFAULT_SCREENSHOT_FRAME_RATE`.
    public static let framesPerSecond: Int32 = 2
    /// `sck-rs` `wait_for_frame`.
    public static let firstFrameWait: Duration = .seconds(3)
    /// `sck-rs` `SCREENSHOT_CALLBACK_TIMEOUT`.
    public static let screenshotTimeout: Duration = .seconds(8)
    /// `sck-rs` stream start bound.
    public static let startTimeout: Duration = .seconds(10)
    /// `sck-rs` retries when ScreenCaptureKit lists no displays but CoreGraphics does (after wake).
    static let contentRetryDelays: [Duration] = [.milliseconds(200), .milliseconds(500), .seconds(1), .seconds(2), .seconds(3)]

    private struct Target: Equatable {
        var display: CGDirectDisplayID
        var excluded: Set<pid_t>
    }

    private struct Prepared {
        var target: Target
        var filter: SCContentFilter
        var configuration: SCStreamConfiguration
        var displayFrame: ScreenRect
    }

    private let policy: PrivacyPolicy
    private var prepared: Prepared?
    private var stream: SCStream?
    private var output: StreamOutput?
    private let sampleQueue = DispatchQueue(label: "com.neuroprod.observer.screen-stream")
    /// Shared with the stream callback so `deliverySequence` can be read without the actor.
    private nonisolated let currentOutput = OSAllocatedUnfairLock<StreamOutput?>(initialState: nil)

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "screen")

    /// The observer itself (`policy.ownPID`) and every running app the policy excludes are left
    /// out of every stream and screenshot.
    public init(policy: PrivacyPolicy) {
        self.policy = policy
    }

    /// Whether Screen Recording preflight says granted (`CGPreflightScreenCaptureAccess`).
    public nonisolated static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    // MARK: Display choice

    /// The display to capture: the one containing the focused window's center, else the one under
    /// the cursor (screenpipe's `focused_window_is_on_monitor` and `pick_monitor`).
    public nonisolated static func display(for windowFrame: ScreenRect?) -> CGDirectDisplayID? {
        let displays = activeDisplays()
        if let display = DisplayGeometry.display(owning: windowFrame, displays: displays) {
            return display
        }
        let cursor = CGEvent(source: nil)?.location ?? .zero
        return DisplayGeometry.display(at: cursor.x, cursor.y, displays: displays) ?? CGMainDisplayID()
    }

    nonisolated static func activeDisplays() -> [(id: CGDirectDisplayID, frame: ScreenRect)] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { id in
            (id, ScreenRect(CGDisplayBounds(id)))
        }
    }

    // MARK: Frames

    /// The stream's latest frame of `display`, or a one-off screenshot when the stream can't give one.
    public func latestFrame(display: CGDirectDisplayID) async throws -> CapturedFrame {
        let prepared = try await prepare(display: display)
        await ensureStream(prepared)
        let deadline = ContinuousClock.now + Self.firstFrameWait
        waiting: while let output {
            switch output.latest() {
            case .frame(let buffer, let at):
                return CapturedFrame(pixelBuffer: buffer, displayID: display, displayFrame: prepared.displayFrame, capturedAt: at)
            case .failed:
                // Recreated on the next capture.
                await release()
                break waiting
            case .waiting:
                guard ContinuousClock.now < deadline else { break waiting }
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        return try await screenshot(prepared)
    }

    /// A one-off screenshot of `display` with the stream's filter.
    public func freshFrame(display: CGDirectDisplayID) async throws -> CapturedFrame {
        try await screenshot(try await prepare(display: display))
    }

    /// Callbacks the current stream has delivered; nil when there is no stream.
    public nonisolated var deliverySequence: UInt64? {
        currentOutput.withLock { $0?.sequence }
    }

    /// The display the stream or cached filter is for.
    public var currentDisplay: CGDirectDisplayID? { prepared?.target.display }

    /// Stops the stream (pause, lock, focus left its display). The next capture recreates it.
    public func release() async {
        guard let stream else { return }
        self.stream = nil
        output = nil
        currentOutput.withLock { $0 = nil }
        do {
            try await stream.stopCapture()
        } catch {
            Self.logger.debug("stopCapture failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Stops the stream and forgets the filter, so the next capture re-reads the displays and
    /// apps (unlock, wake, display reconfiguration, a frozen stream).
    public func invalidate() async {
        await release()
        prepared = nil
    }

    // MARK: Stream

    private func prepare(display: CGDirectDisplayID) async throws -> Prepared {
        let target = Target(display: display, excluded: excludedPIDs())
        if let prepared, prepared.target == target { return prepared }
        await release()
        prepared = nil

        let content = try await Self.shareableContent()
        guard !content.displays.isEmpty else { throw ScreenCaptureError.noDisplays }
        guard let scDisplay = content.displays.first(where: { $0.displayID == display }) else {
            throw ScreenCaptureError.displayNotFound(display)
        }
        let apps = content.applications.filter { target.excluded.contains($0.processID) }
        let filter = SCContentFilter(display: scDisplay, excludingApplications: apps, exceptingWindows: [])
        if #available(macOS 14.2, *) {
            filter.includeMenuBar = true
        }
        let configuration = SCStreamConfiguration()
        if let size = DisplayGeometry.nativePixelSize(points: ScreenRect(filter.contentRect), scale: Double(filter.pointPixelScale)) {
            configuration.width = size.width
            configuration.height = size.height
        }
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.scalesToFit = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: Self.framesPerSecond)
        if #available(macOS 15.0, *) {
            configuration.showMouseClicks = false
        }
        let result = Prepared(
            target: target, filter: filter, configuration: configuration,
            displayFrame: ScreenRect(CGDisplayBounds(display)))
        prepared = result
        return result
    }

    private func ensureStream(_ prepared: Prepared) async {
        guard stream == nil else { return }
        let output = StreamOutput()
        let stream = SCStream(filter: prepared.filter, configuration: prepared.configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
            // A start that completes after the timeout is stopped again, so no stream is left running.
            try await Self.withTimeout(Self.startTimeout, "stream start", onLate: { _ in
                Task { try? await stream.stopCapture() }
            }) { try await stream.startCapture() }
        } catch {
            Self.logger.error("screen stream failed to start: \(error.localizedDescription, privacy: .public)")
            return
        }
        guard self.stream == nil, self.prepared?.target == prepared.target else {
            // Another capture started a stream, or the target changed, while this one was starting.
            try? await stream.stopCapture()
            return
        }
        self.stream = stream
        self.output = output
        currentOutput.withLock { $0 = output }
    }

    private func screenshot(_ prepared: Prepared) async throws -> CapturedFrame {
        let filter = prepared.filter
        let configuration = prepared.configuration
        let sample = try await Self.withTimeout(Self.screenshotTimeout, "screenshot") {
            SampleBox(try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration))
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sample.buffer) else { throw ScreenCaptureError.noFrame }
        return CapturedFrame(pixelBuffer: buffer, displayID: prepared.target.display, displayFrame: prepared.displayFrame, capturedAt: Date())
    }

    /// The observer and every running app the policy excludes, so their windows aren't drawn.
    private func excludedPIDs() -> Set<pid_t> {
        var pids: Set<pid_t> = [policy.ownPID ?? ProcessInfo.processInfo.processIdentifier]
        for app in NSWorkspace.shared.runningApplications {
            if let name = AppIdentity.name(pid: app.processIdentifier), !policy.shouldCaptureApp(name) {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    private static func shareableContent() async throws -> SCShareableContent {
        var delays = contentRetryDelays[...]
        while true {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            if !content.displays.isEmpty || activeDisplays().isEmpty { return content }
            guard let delay = delays.popFirst() else { return content }
            try await Task.sleep(for: delay)
        }
    }

    /// Runs `work`, giving up after `limit`. ScreenCaptureKit's async calls ignore task
    /// cancellation and sometimes never complete (after wake or a display change), so the work is
    /// abandoned rather than awaited; a result that arrives late goes to `onLate`.
    private static func withTimeout<T: Sendable>(
        _ limit: Duration, _ what: String,
        onLate: @escaping @Sendable (T) -> Void = { _ in },
        _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let finished = OSAllocatedUnfairLock(initialState: false)
        let claim: @Sendable () -> Bool = { finished.withLock { done in defer { done = true }; return !done } }
        return try await withCheckedThrowingContinuation { continuation in
            Task {
                do {
                    let value = try await work()
                    if claim() { continuation.resume(returning: value) } else { onLate(value) }
                } catch {
                    if claim() { continuation.resume(throwing: error) }
                }
            }
            Task {
                try? await Task.sleep(for: limit)
                if claim() { continuation.resume(throwing: ScreenCaptureError.timedOut(what)) }
            }
        }
    }
}

private struct SampleBox: @unchecked Sendable {
    let buffer: CMSampleBuffer
    init(_ buffer: CMSampleBuffer) { self.buffer = buffer }
}

/// Receives stream callbacks on the sample queue and keeps the latest complete frame.
final class StreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    enum Latest {
        case frame(CVPixelBuffer, Date)
        case waiting
        case failed
    }

    private struct State {
        var frame: CVPixelBuffer?
        var receivedAt = Date()
        var sequence: UInt64 = 0
        var failed = false
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    var sequence: UInt64 { state.withLock { $0.sequence } }

    func latest() -> Latest {
        state.withLockUnchecked { state in
            if state.failed { return .failed }
            if let frame = state.frame { return .frame(frame, state.receivedAt) }
            return .waiting
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen else { return }
        let status = Self.status(of: sampleBuffer)
        let buffer = status == .complete ? CMSampleBufferGetImageBuffer(sampleBuffer) : nil
        // Never block the callback, as screenpipe's `try_lock`.
        _ = state.withLockIfAvailableUnchecked { state in
            state.sequence &+= 1
            switch status {
            case .complete:
                state.frame = buffer
                state.receivedAt = Date()
            case .idle:
                // Static screen: the last complete frame is still current.
                if state.frame != nil { state.receivedAt = Date() }
            default:
                state.frame = nil
            }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        ScreenCapturer.logger.error("screen stream stopped: \(error.localizedDescription, privacy: .public)")
        state.withLock {
            $0.failed = true
            $0.frame = nil
        }
    }

    private static func status(of sampleBuffer: CMSampleBuffer) -> SCFrameStatus? {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int
        else { return nil }
        return SCFrameStatus(rawValue: raw)
    }
}
