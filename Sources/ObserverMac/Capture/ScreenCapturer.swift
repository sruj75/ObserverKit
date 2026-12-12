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
    /// The windows to leave out couldn't be worked out in time and the last answer is too old, so
    /// the frame is stored without pixels (screenpipe's `skip_pixels_for_unknown_exclusions`).
    case exclusionUnknown
}

/// Screenshots of one display from a persistent ScreenCaptureKit stream, with one-off screenshots
/// where pixels must be current.
///
/// Ported from screenpipe's macOS 14+ stream (`screenshot_privacy/stream.rs`) and its `sck-rs`
/// capture paths, whose exclusion model we use:
/// - Content: the whole display minus the on-screen windows of the observer and the excluded apps
///   and every on-screen private window (`PrivacyPolicy.excludedScreenWindows`, screenpipe's
///   `get_excluded_sck_window_ids`), filtered at the source by window; the menu bar included on
///   14.2+.
/// - Config: native pixel size, BGRA, no cursor or click highlights, scaled to fit, 2 fps.
/// - The stream keeps the latest complete frame. An idle callback (static screen) keeps it; any
///   other status clears it. `deliverySequence` counts every callback, idle ones included, for
///   `StreamLivenessWatch`.
/// - `latestFrame` returns the stream's frame, waiting up to 3 s for the first one, and falls back
///   to a one-off screenshot when the stream fails or stays empty (`capture_monitor_async`,
///   `wait_for_frame`).
/// - `freshFrame` is always a one-off `SCScreenshotManager` screenshot with the same filter
///   (`capture_image_fresh_scaled_excluding`).
/// - The stream is recreated, never updated, when the display or the excluded windows change, and
///   after it stops with an error. `release()` stops it; `invalidate()` also drops the cached
///   filter (display reconfiguration).
/// - As screenpipe's stream slot (`active` plus a generation): nothing waits for a stop, and a
///   stream whose start finishes after a release is stopped instead of installed, so a pause
///   during a start leaves no stream running.
///
/// Guarantee: no window that was on screen when the windows were last listed (each capture lists
/// them and rebuilds the filter when they changed) and belongs to the observer or an excluded app,
/// or was found private by its window-server title or by the browser's answer with Automation
/// granted, is drawn into a frame. A window opened after that listing can be, as in screenpipe.
/// Chrome's window-server title has no marker, so without Automation its unfocused incognito
/// windows are drawn, as in screenpipe; Arc and Dia private windows are found only by
/// `AXIdentifier`, when focused (`FrameGate`, which decides whether the focused window is stored).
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
        var excludedWindows: Set<UInt32>
    }

    private struct Prepared {
        var target: Target
        var filter: SCContentFilter
        var configuration: SCStreamConfiguration
        var displayFrame: ScreenRect
    }

    private let policy: PrivacyPolicy
    private let probe: BrowserPrivacyProbe
    private var exclusionCache = ScreenExclusionCache()
    /// One exclusion refresh at a time; a stalled one blocks no further threads.
    private var refreshingExclusion = false
    private var prepared: Prepared?
    /// Incremented by every `release()`; a stream whose caller began under an older generation is
    /// stopped instead of installed.
    private var generation: UInt64 = 0
    private var stream: SCStream?
    /// What the running stream's filter was built for: overlapping captures can prepare different
    /// targets, so a frame is taken only from a stream built for the caller's own target.
    private var streamTarget: Target?
    private var output: StreamOutput?
    private let sampleQueue = DispatchQueue(label: "com.neuroprod.observer.screen-stream")
    /// Shared with the stream callback so `deliverySequence` can be read without the actor.
    private nonisolated let currentOutput = OSAllocatedUnfairLock<StreamOutput?>(initialState: nil)

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "screen")

    /// The windows of the observer itself (`policy.ownPID`) and of every running app the policy
    /// excludes, and every private window (by title, or by `probe` when Automation is granted), are
    /// left out of every stream and screenshot.
    public init(policy: PrivacyPolicy, probe: BrowserPrivacyProbe) {
        self.policy = policy
        self.probe = probe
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
    /// `preview` is for the visual check, whose frame is never stored: it may use excluded windows
    /// of any age, or none, when working them out stalls.
    public func latestFrame(display: CGDirectDisplayID, preview: Bool = false) async throws -> CapturedFrame {
        // Read before any await: a release while this call waits must also stop its stream.
        let started = generation
        let prepared = try await prepare(display: display, forStorage: !preview)
        await ensureStream(prepared, generation: started)
        let deadline = ContinuousClock.now + Self.firstFrameWait
        // Only a stream built for this call's filter (a concurrent call may have installed one for
        // another), and only that one: a release or rebuild while waiting ends the wait.
        let startedOutput = streamTarget == prepared.target ? output : nil
        waiting: while let output, let startedOutput, output === startedOutput {
            switch output.latest() {
            case .frame(let buffer, let at):
                return CapturedFrame(pixelBuffer: buffer, displayID: display, displayFrame: prepared.displayFrame, capturedAt: at)
            case .failed:
                // Recreated on the next capture.
                dropStream()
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
        try await screenshot(try await prepare(display: display, forStorage: true))
    }

    /// Callbacks the current stream has delivered; nil when there is no stream.
    public nonisolated var deliverySequence: UInt64? {
        currentOutput.withLock { $0?.sequence }
    }

    /// The display the stream or cached filter is for.
    public var currentDisplay: CGDirectDisplayID? { prepared?.target.display }

    /// Stops the stream (pause, lock, focus left its display). The next capture recreates it.
    /// The stop isn't awaited (screenpipe: "No thread waits for stop"): `stopCapture` can hang
    /// after wake or a display change.
    public func release() {
        generation &+= 1
        dropStream()
    }

    private func dropStream() {
        guard let stream else { return }
        self.stream = nil
        streamTarget = nil
        output = nil
        currentOutput.withLock { $0 = nil }
        Self.stop(stream)
    }

    /// Stops the stream and forgets the filter, so the next capture re-reads the displays and
    /// apps (unlock, wake, display reconfiguration, a frozen stream).
    public func invalidate() {
        release()
        prepared = nil
    }

    // MARK: Stream

    private func prepare(display: CGDirectDisplayID, forStorage: Bool) async throws -> Prepared {
        guard let excludedWindows = await excludedWindows(forStorage: forStorage) else { throw ScreenCaptureError.exclusionUnknown }
        let target = Target(display: display, excludedWindows: excludedWindows)
        if let prepared, prepared.target == target { return prepared }
        dropStream()
        prepared = nil

        let content = try await Self.shareableContent()
        guard !content.displays.isEmpty else { throw ScreenCaptureError.noDisplays }
        guard let scDisplay = content.displays.first(where: { $0.displayID == display }) else {
            throw ScreenCaptureError.displayNotFound(display)
        }
        let excluded = content.windows.filter { excludedWindows.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excluded)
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

    /// Starts a stream for `prepared` unless one for its target runs; `started` is the generation
    /// when the caller began.
    private func ensureStream(_ prepared: Prepared, generation started: UInt64) async {
        guard generation == started, stream == nil || streamTarget != prepared.target else { return }
        // A stream built for another call's target is replaced, not reused.
        dropStream()
        let output = StreamOutput()
        let stream = SCStream(filter: prepared.filter, configuration: prepared.configuration, delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: sampleQueue)
            // A start that completes after the timeout is stopped again, so no stream is left running.
            guard try await withDeadline(Self.startTimeout, onLate: { _ in Self.stop(stream) }, {
                try await stream.startCapture()
            }) != nil else { throw ScreenCaptureError.timedOut("stream start") }
        } catch {
            Self.logger.error("screen stream failed to start: \(String(describing: error), privacy: .public)")
            return
        }
        guard generation == started, self.stream == nil else {
            // Released, or another capture started a stream, while this one was starting.
            Self.stop(stream)
            return
        }
        self.stream = stream
        streamTarget = prepared.target
        self.output = output
        currentOutput.withLock { $0 = output }
    }

    private func screenshot(_ prepared: Prepared) async throws -> CapturedFrame {
        let filter = prepared.filter
        let configuration = prepared.configuration
        guard let sample = try await withDeadline(Self.screenshotTimeout, {
            SampleBox(try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter, configuration: configuration))
        }) else { throw ScreenCaptureError.timedOut("screenshot") }
        guard let buffer = CMSampleBufferGetImageBuffer(sample.buffer) else { throw ScreenCaptureError.noFrame }
        return CapturedFrame(pixelBuffer: buffer, displayID: prepared.target.display, displayFrame: prepared.displayFrame, capturedAt: Date())
    }

    /// The windows to leave out now, worked out off the actor (the window list and the browser
    /// query can stall) within `ScreenExclusionCache.refreshTimeout`, one refresh at a time; a
    /// refresh that finishes late still updates the cache. Otherwise the cache's fallback. Nil:
    /// withhold the pixels.
    private func excludedWindows(forStorage: Bool) async -> Set<UInt32>? {
        if !refreshingExclusion {
            refreshingExclusion = true
            let (policy, probe) = (policy, probe)
            let refreshed = try? await withDeadline(ScreenExclusionCache.refreshTimeout, onLate: { [weak self] late in
                Task { await self?.exclusionRefreshed(late.windows, listedAt: late.listedAt) }
            }) {
                await DispatchQueue.global(qos: .userInitiated).perform {
                    let listedAt = ContinuousClock.now
                    let windows = PrivacyPolicy.excludedScreenWindows(Self.onScreenWindows(), excludedAppPIDs: Self.excludedPIDs(policy)) {
                        probe.isIncognito(appName: $0.ownerName, title: $0.title)
                    }
                    return (windows: windows, listedAt: listedAt)
                }
            }
            if let refreshed {
                exclusionRefreshed(refreshed.windows, listedAt: refreshed.listedAt)
                return refreshed.windows
            }
            Self.logger.warning("window exclusion refresh did not finish in time")
        }
        return exclusionCache.fallback(forStorage: forStorage, now: .now)
    }

    /// `listedAt` is when the windows were listed, so a refresh that stalled in the browser query
    /// isn't taken for a fresh one.
    private func exclusionRefreshed(_ windows: Set<UInt32>, listedAt: ContinuousClock.Instant) {
        refreshingExclusion = false
        exclusionCache.store(windows, now: listedAt)
    }

    /// The observer and every running app the policy excludes, whose windows aren't drawn.
    private nonisolated static func excludedPIDs(_ policy: PrivacyPolicy) -> Set<pid_t> {
        var pids: Set<pid_t> = [policy.ownPID ?? ProcessInfo.processInfo.processIdentifier]
        for app in NSWorkspace.shared.runningApplications {
            if let name = AppIdentity.name(pid: app.processIdentifier), !policy.shouldCaptureApp(name) {
                pids.insert(app.processIdentifier)
            }
        }
        return pids
    }

    /// The window server's on-screen windows, front to back. Titles need Screen Recording, which
    /// every screenshot needs anyway.
    nonisolated static func onScreenWindows() -> [ScreenWindow] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let id = info[kCGWindowNumber as String] as? UInt32,
                  let pid = info[kCGWindowOwnerPID as String] as? Int32
            else { return nil }
            return ScreenWindow(
                id: id, ownerName: info[kCGWindowOwnerName as String] as? String ?? "", pid: pid,
                title: info[kCGWindowName as String] as? String ?? "",
                layer: info[kCGWindowLayer as String] as? Int ?? 0)
        }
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

    private static func stop(_ stream: SCStream) {
        Task {
            do {
                try await stream.stopCapture()
            } catch {
                logger.debug("stopCapture failed: \(error.localizedDescription, privacy: .public)")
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
