/// Which Accessibility roles and attributes the macOS readers use, ported from screenpipe.
///
/// The adapters in `ObserverMac` read attributes and ask these rules what to do with them, so the
/// choices are unit-tested without Accessibility permission.
public enum AXRules {
    // MARK: Window text walk (screenpipe `tree/macos.rs`)

    /// Roles whose subtree the text walk skips entirely (`should_skip_role`). `AXSecureTextField`
    /// is here, so a password field's value is never read into frame text.
    public static let skippedRoles: Set<String> = [
        "AXScrollBar", "AXImage", "AXSplitter", "AXGrowArea", "AXMenuBar", "AXMenu", "AXToolbar",
        "AXSecureTextField", "AXMenuBarItem", "AXRuler", "AXRulerMarker", "AXBusyIndicator",
        "AXProgressIndicator",
    ]

    /// Roles whose value, title or description is user-visible text (`should_extract_text`).
    public static let textRoles: Set<String> = [
        "AXStaticText", "AXTextField", "AXTextArea", "AXButton", "AXMenuItem", "AXCell", "AXHeading",
        "AXLink", "AXMenuButton", "AXPopUpButton", "AXComboBox", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXTab",
    ]

    /// Containers whose own `AXValue` is appended to the text without becoming a text node.
    public static let valueContainerRoles: Set<String> = ["AXWebArea", "AXGroup"]

    /// Roles whose `AXValue` is their text.
    static let valueTextRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXStaticText"]

    /// The text a node contributes, as screenpipe's `extract_text`: the value of text fields, text
    /// areas, combo boxes and static text, else the title, else the description; nil when all are
    /// empty. The result is trimmed, as the node text screenpipe stores.
    public static func nodeText(role: String, value: String?, title: String?, description: String?) -> String? {
        let candidates = valueTextRoles.contains(role) ? [value, title, description] : [title, description]
        guard let text = candidates.lazy.compactMap({ $0 }).first(where: { !$0.isEmpty }) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Screenpipe's `append_text`: trims, skips empty text, and joins with "\n".
    public static func appendText(_ text: String, to buffer: inout String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !buffer.isEmpty { buffer += "\n" }
        buffer += trimmed
    }

    /// Screenpipe's `max_text_length`: walk text is cut at a character boundary at this many bytes.
    public static let maxWalkTextBytes = 50_000

    /// Cuts text to at most `maxBytes` UTF-8 bytes at a character boundary, without a marker.
    public static func cutUTF8(_ text: String, maxBytes: Int) -> String {
        guard text.utf8.count > maxBytes else { return text }
        var used = 0
        return String(text.unicodeScalars.prefix { used += UTF8.width($0); return used <= maxBytes })
    }

    /// Apps whose window is never walked (screenpipe's walk-only `EXCLUDED_APPS` entries that the
    /// privacy policy doesn't already cover): the login window, and Apple's screenshot UI, whose
    /// drag stutters while it answers AX queries. Frames are unaffected. Lowercased substrings.
    public static let unwalkedApps = ["loginwindow", "screencaptureui", "screenshot"]

    public static func isUnwalkedApp(_ appName: String) -> Bool {
        let lower = appName.lowercased()
        return unwalkedApps.contains { lower.contains($0) }
    }

    /// Roles a window resolves to (`is_window_role`).
    public static func isWindowRole(_ role: String?) -> Bool {
        role == "AXWindow" || role == "AXDialog" || role == "AXSheet"
    }

    /// Roles that take typed input (`is_editable_role`). The walker sets only
    /// `AXManualAccessibility` while one is focused.
    public static func isEditableRole(_ role: String) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSecureTextField"].contains(role)
    }

    // MARK: Clicked and focused elements (screenpipe `platform/macos.rs`)

    /// Whether a clicked element's value is stored: roles containing TextField, TextArea or ComboBox.
    public static func clickValueAllowed(role: String) -> Bool {
        ["TextField", "TextArea", "ComboBox"].contains { role.contains($0) }
    }

    /// Whether a focused element's value is stored: the click roles plus SearchField and TextInput.
    public static func focusValueAllowed(role: String) -> Bool {
        ["TextField", "TextArea", "ComboBox", "SearchField", "TextInput"].contains { role.contains($0) }
    }

    /// A clicked element's name: the first non-empty of title, description, value (only for roles
    /// containing Button, MenuItem or Link), and role description.
    public static func clickName(
        role: String, title: String?, description: String?, value: () -> String?, roleDescription: () -> String?
    ) -> String? {
        if let title = nonEmpty(title) { return title }
        if let description = nonEmpty(description) { return description }
        if ["Button", "MenuItem", "Link"].contains(where: { role.contains($0) }), let value = nonEmpty(value()) {
            return value
        }
        return nonEmpty(roleDescription())
    }

    /// A focused element's name: the first non-empty of title, description and role description.
    public static func focusName(title: String?, description: String?, roleDescription: () -> String?) -> String? {
        nonEmpty(title) ?? nonEmpty(description) ?? nonEmpty(roleDescription())
    }

    /// The label a labeled-descendant search accepts (`element_label`): the first attribute present
    /// of title, value and description (a blank title blocks the others), trimmed; nil when empty.
    public static func label(title: String?, value: String?, description: String?) -> String? {
        let text = title ?? value ?? description
        return nonEmpty(text?.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }
}
