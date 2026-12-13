import Foundation

/// Where a frame's `full_text` came from: `frames.text_source`.
package enum TextSource: String, Sendable, CaseIterable {
    case accessibility
    case ocr
    /// Accessibility text plus OCR text.
    case hybrid
}

/// One `frames` row before it is stored. `id` and `snapshot_path` are assigned by `EventWriter`.
package struct FrameRecord: Sendable, Equatable {
    package var timestamp: Date
    /// The captured display; stored as `device_name` `monitor_<id>`.
    package var displayID: UInt32
    package var appName: String?
    package var windowName: String?
    package var browserURL: String?
    package var focused: Bool
    package var accessibilityText: String?
    package var fullText: String?
    package var textSource: TextSource?
    package var captureTrigger: CaptureTrigger
    package var contentHash: Int64?

    package init(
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

    package var deviceName: String { "monitor_\(displayID)" }
}
