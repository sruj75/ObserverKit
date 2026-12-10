import Foundation

/// Where a frame's `full_text` came from: `frames.text_source`, named as in screenpipe.
public enum TextSource: String, Sendable, CaseIterable {
    case accessibility
    case ocr
    /// Accessibility text plus OCR text.
    case hybrid
}

/// One `frames` row before it is stored. `id` and `snapshot_path` are assigned by `EventWriter`.
public struct FrameRecord: Sendable, Equatable {
    public var timestamp: Date
    /// The captured display; stored as `device_name` `monitor_<id>`, screenpipe's format.
    public var displayID: UInt32
    public var appName: String?
    public var windowName: String?
    public var browserURL: String?
    public var focused: Bool
    public var accessibilityText: String?
    public var fullText: String?
    public var textSource: TextSource?
    public var captureTrigger: CaptureTrigger
    public var contentHash: Int64?

    public init(
        timestamp: Date,
        displayID: UInt32,
        appName: String? = nil,
        windowName: String? = nil,
        browserURL: String? = nil,
        focused: Bool = true,
        accessibilityText: String? = nil,
        fullText: String? = nil,
        textSource: TextSource? = nil,
        captureTrigger: CaptureTrigger,
        contentHash: Int64? = nil
    ) {
        self.timestamp = timestamp
        self.displayID = displayID
        self.appName = appName
        self.windowName = windowName
        self.browserURL = browserURL
        self.focused = focused
        self.accessibilityText = accessibilityText
        self.fullText = fullText
        self.textSource = textSource
        self.captureTrigger = captureTrigger
        self.contentHash = contentHash
    }

    public var deviceName: String { "monitor_\(displayID)" }
}
