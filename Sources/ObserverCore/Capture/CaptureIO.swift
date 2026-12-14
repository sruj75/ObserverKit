import Foundation

/// One screenshot as `CaptureLoop` sees it.
package protocol CaptureShot: Sendable {
    var capturedAt: Date { get }
    /// Lends the pixels for the visual check and the liveness watch; nil when they can't be read.
    func withBGRA<R>(_ body: (BGRAFrame) throws -> R) rethrows -> R?
    /// The stored snapshot, encoded off the caller's executor; nil when encoding fails.
    func jpeg() async -> Data?
}

/// Everything `CaptureLoop` asks of the system, so the capture sequence runs in `ObserverCore`
/// and its tests run against a fake.
package protocol CaptureIO: Sendable {
    associatedtype Shot: CaptureShot

    /// Accessibility: the focused window, its text and its privacy checks all need it.
    var canReadWindows: Bool { get }
    /// Screen Recording.
    var canScreenshot: Bool { get }
    /// The recording gate is open.
    var isRecording: Bool { get }
    /// The screen stream's delivery count, for `StreamLivenessWatch`.
    var deliverySequence: UInt64? { get }

    /// The latest focus, with the app under its localized name, as frames name it.
    func focus() -> FocusSnapshot
    /// The focused window's text, behind the frame gate: an excluded app or a private window is
    /// `.skipped` and never walked.
    func readWindow(pid: Int32, appName: String) async -> WindowTextResult
    /// Whether a window may be stored in a frame (the frame gate).
    func allowsFrame(_ target: PrivacyTarget) async -> Bool
    /// The display showing `windowFrame`, else the one under the cursor.
    func display(for windowFrame: ScreenRect?) -> UInt32?
    /// A one-off screenshot when `fresh`, else the stream's latest frame. Nil when the windows to
    /// leave out are unknown: the frame is then stored without pixels. Throws when it failed, having
    /// logged anything worth logging.
    func screenshot(display: UInt32, fresh: Bool) async throws -> Shot?
    /// The frame for the visual check: the stream's latest of the last captured display.
    func probeFrame() async throws -> Shot?
    /// OCR of `shot`, cropped to `window` when known.
    func recognize(_ shot: Shot, window: ScreenRect?) async -> String?
    /// Writes the frame and links `tokens` to it; returns its id.
    func insertFrame(_ record: FrameRecord, jpeg: Data?, tokens: [UUID]) async throws -> Int64
    /// Links events to a stored frame. Returns at once; the write happens in the background.
    func link(tokens: [UUID], toFrame frameID: Int64)
    /// Rebuilds the screen stream and its filter on the next screenshot.
    func rebuildStream() async
    /// Stops the screen stream.
    func releaseStream() async
}
