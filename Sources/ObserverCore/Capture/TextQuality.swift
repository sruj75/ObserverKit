/// One piece of text from the focused window's Accessibility tree, with the role of its element.
package struct TextNode: Sendable, Equatable {
    package var role: String
    package var text: String

    package init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

/// Whether Accessibility text is too thin to stand alone, so OCR should run as well.
package enum TextQuality {
    /// UI-control roles whose text is chrome, not document content.
    package static let chromeRoles: Set<String> = [
        "AXButton", "AXMenuItem", "AXMenuBar", "AXMenu", "AXToolbar", "AXTabGroup", "AXTab",
        "AXPopUpButton", "AXCheckBox", "AXRadioButton", "AXDisclosureTriangle", "AXSlider",
        "AXIncrementor", "AXComboBox", "AXScrollBar",
    ]

    /// Canvas-rendered apps, matched in the lowercased window title.
    package static let canvasTitlePatterns = [
        "google docs", "google sheets", "google slides", "google drawings",
        "figma", "excalidraw", "miro", "canva", "tldraw",
    ]

    /// Canvas-rendered apps, matched in the lowercased browser URL.
    package static let canvasURLPatterns = [
        "docs.google.com", "sheets.google.com", "slides.google.com",
        "figma.com", "excalidraw.com", "miro.com", "tldraw.com",
    ]

    /// Thin when the window is a known canvas app, when the nodes hold under 100 bytes of text, or when
    /// under 30% of those bytes come from non-chrome roles. Lengths are UTF-8 bytes.
    package static func isThin(nodes: [TextNode], windowTitle: String?, browserURL: String?) -> Bool {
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
