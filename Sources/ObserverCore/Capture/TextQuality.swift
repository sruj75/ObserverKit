/// One piece of text from the focused window's Accessibility tree, with the role of its element.
public struct TextNode: Sendable, Equatable {
    public var role: String
    public var text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

/// Whether Accessibility text is too thin to stand alone: a port of screenpipe's `a11y_content_is_thin`.
///
/// Screenpipe applies it only when the window has some Accessibility text, and runs OCR when the text is
/// empty or thin.
public enum TextQuality {
    /// UI-control roles whose text is chrome, not document content (screenpipe's `CHROME_ROLES`).
    public static let chromeRoles: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBar", "AXMenu", "AXToolbar", "AXTabGroup", "AXTab",
        "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXSlider",
        "AXIncrementor", "AXComboBox", "AXScrollBar",
    ]

    /// Canvas-rendered apps, matched in the lowercased window title (screenpipe's `CANVAS_APP_PATTERNS`).
    public static let canvasTitlePatterns = [
        "google docs", "google sheets", "google slides", "google drawings",
        "figma", "excalidraw", "miro", "canva", "tldraw",
    ]

    /// Canvas-rendered apps, matched in the lowercased browser URL (screenpipe's `CANVAS_URL_PATTERNS`).
    public static let canvasURLPatterns = [
        "docs.google.com", "sheets.google.com", "slides.google.com",
        "figma.com", "excalidraw.com", "miro.com", "tldraw.com",
    ]

    /// Thin when the window is a known canvas app, when the nodes hold under 100 bytes of text, or when
    /// under 30% of those bytes come from non-chrome roles. Lengths are UTF-8 bytes, as in screenpipe.
    public static func isThin(nodes: [TextNode], windowTitle: String?, browserURL: String?) -> Bool {
        if let title = windowTitle?.lowercased(), canvasTitlePatterns.contains(where: title.contains) {
            return true
        }
        if let url = browserURL?.lowercased(), canvasURLPatterns.contains(where: url.contains) {
            return true
        }

        var total = 0
        var content = 0
        for node in nodes {
            let length = node.text.utf8.count
            total += length
            if !chromeRoles.contains(node.role) {
                content += length
            }
        }
        if total < 100 { return true }
        return Double(content) / Double(total) < 0.3
    }
}
