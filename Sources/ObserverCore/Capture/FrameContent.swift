extension CaptureTrigger {
    /// Whether this capture needs a one-off screenshot instead of the stream's latest frame
    /// (screenpipe's `capture_needs_fresh_pixels`; a focused-app change also needs one).
    public var needsFreshPixels: Bool {
        switch self {
        case .appSwitch, .windowFocus, .click, .visualChange: true
        case .typingPause, .scrollStop, .keyPress, .clipboard, .idle, .manual: false
        }
    }
}

/// A frame's stored text, as screenpipe's `paired_capture` chooses it.
public struct FrameContent: Sendable, Equatable {
    public var accessibilityText: String?
    public var fullText: String?
    public var textSource: TextSource?
    /// `ContentHash` of the Accessibility text, or of the OCR text when there is none.
    public var contentHash: Int64?

    /// Whether to run OCR: the Accessibility text is empty or thin (`TextQuality.isThin`).
    public static func needsOCR(accessibilityText: String?, nodes: [TextNode], windowTitle: String?, browserURL: String?) -> Bool {
        guard let accessibilityText, !accessibilityText.isEmpty else { return true }
        return TextQuality.isThin(nodes: nodes, windowTitle: windowTitle, browserURL: browserURL)
    }

    /// Combines the texts. Empty strings count as missing.
    /// - OCR only: `ocr`. Both: `hybrid`, `full_text` = Accessibility + "\n" + OCR.
    /// - Accessibility only: `accessibility`. Neither: no text and no hash.
    public static func compose(accessibility: String?, ocr: String?) -> FrameContent {
        let accessibility = accessibility.flatMap { $0.isEmpty ? nil : $0 }
        let ocr = ocr.flatMap { $0.isEmpty ? nil : $0 }
        switch (accessibility, ocr) {
        case let (ax?, ocr?):
            return FrameContent(accessibilityText: ax, fullText: ax + "\n" + ocr, textSource: .hybrid, contentHash: ContentHash.of(ax))
        case let (ax?, nil):
            return FrameContent(accessibilityText: ax, fullText: ax, textSource: .accessibility, contentHash: ContentHash.of(ax))
        case let (nil, ocr?):
            return FrameContent(accessibilityText: nil, fullText: ocr, textSource: .ocr, contentHash: ContentHash.of(ocr))
        case (nil, nil):
            return FrameContent(accessibilityText: nil, fullText: nil, textSource: nil, contentHash: nil)
        }
    }
}
