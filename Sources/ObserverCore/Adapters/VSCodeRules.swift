import Foundation

/// Screenpipe's VS Code terminal handling for the window walk (`tree/macos.rs`).
///
/// VS Code and its forks draw the integrated terminal with xterm.js inside the Electron web area.
/// Its rows sit about 37 levels below the window, past the default depth, and the window title
/// keeps naming the last editor file while the terminal has focus. So for these apps the walk:
/// - goes 40 levels deep;
/// - when the terminal is focused, titles the window "Terminal - <session>" and keeps only text
///   inside the terminal's row list;
/// - otherwise skips that list, so terminal rows don't mix into editor text.
///
/// The terminal's row list is an `AXList` at least 20 levels below the web area (the walk's depth
/// restarts at 0 there); sidebar and editor lists sit 15 levels or less below it.
public enum VSCodeRules {
    /// Screenpipe's `VSCODE_LIKE_APPS`.
    static let apps = ["code", "cursor", "windsurf", "antigravity", "vscodium", "positron", "void", "aide", "trae"]

    /// The walk depth for VS Code-like apps.
    public static let maxDepth = 40
    /// How deep below the web area an `AXList` must be to be the terminal's rows.
    public static let terminalListMinDepth = 20
    /// How many ancestors of the focused element are read to find the terminal.
    static let maxAncestors = 60
    /// How far above the row list a terminal name is searched for.
    static let nameSearchSpan = 12

    /// Screenpipe's `is_vscode_like`: the whole name, or the name followed by a space, so "Xcode"
    /// doesn't match "code".
    public static func isVSCodeLike(_ appName: String) -> Bool {
        AppNameMatch.isNamed(appName, anyOf: apps)
    }

    /// `isVSCodeLike` for the display name or the process name. The process name is the fallback
    /// for this family only: a display name can be rebranded (Cursor's reads "Grok Build"), and
    /// this family changes how the window is walked.
    public static func isVSCodeLike(appName: String, processName: String?) -> Bool {
        isVSCodeLike(appName) || processName.map(isVSCodeLike) == true
    }

    /// Screenpipe's `is_vscode_terminal_list_role`. `depth` counts from the web area.
    public static func isTerminalList(role: String, depth: Int, insideWebArea: Bool) -> Bool {
        insideWebArea && role == "AXList" && depth >= terminalListMinDepth
    }

    /// A terminal label from an attribute string: `parseTerminalName`, else `parseBareDescription`.
    public static func terminalName(_ value: String) -> String? {
        parseTerminalName(value) ?? parseBareDescription(value)
    }

    /// Screenpipe's `parse_vscode_terminal_name`: "Terminal 4, zsh" → "Terminal - zsh",
    /// "Terminal 3" → "Terminal 3", with xterm.js's accessibility hint removed.
    public static func parseTerminalName(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("Terminal ") else { return nil }
        let rest = trimmed.dropFirst("Terminal ".count)
        let index = rest.prefix { $0.isASCII && $0.isNumber }
        guard !index.isEmpty else { return nil }
        let after = rest.dropFirst(index.count)
        if after.isEmpty || after == " " {
            return "Terminal \(index)"
        }
        let sessionRaw: Substring
        if after.hasPrefix(", ") {
            sessionRaw = after.dropFirst(2)
        } else if after.hasPrefix(",") {
            sessionRaw = after.dropFirst()
        } else {
            return nil
        }
        let session = stripHint(sessionRaw.trimmingCharacters(in: .whitespacesAndNewlines))
        return session.isEmpty ? "Terminal \(index)" : "Terminal - \(session)"
    }

    /// Screenpipe's `parse_xterm_bare_desc`: "zsh Use ⌥F1 for terminal accessibility help" →
    /// "Terminal - zsh". The hint must be present; it is what tells a terminal apart from any
    /// other one-word label.
    public static func parseBareDescription(_ value: String) -> String? {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hintMarkers.contains(where: { raw.contains($0) }) else { return nil }
        let stripped = stripHint(raw)
        guard !stripped.isEmpty, !stripped.contains(" "), stripped != "Terminal",
              stripped.utf8.count <= 40
        else { return nil }
        return "Terminal - \(stripped)"
    }

    /// xterm.js appends " Use ⌥F1 for terminal accessibility help" (or ⌘ or ^) to its labels.
    static let hintMarkers = [" Use \u{2325}", " Use \u{2318}", " Use ^"]

    /// Screenpipe's `strip_xterm_ax_hint`: the markers are tried in order, and the text before
    /// the first one found is kept, trimmed.
    static func stripHint(_ value: String) -> String {
        for marker in hintMarkers {
            if let range = value.range(of: marker) {
                return value[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return value
    }

    /// Screenpipe's `vscode_terminal_window_name`: the terminal's label when the focused element
    /// is inside the integrated terminal, else nil (the window title stays).
    ///
    /// Walks up from the focused element to the web area. The terminal is focused when the web
    /// area is at least 20 levels up and either an ancestor's description or title names a
    /// terminal (typing in its input), or the closest `AXList` ancestor is itself at least 20
    /// levels below the web area (a selected output row). In the second case the name is searched
    /// for in the 11 ancestors above that list, else "Terminal".
    public static func terminalWindowName<Node>(
        focused: Node,
        role: (Node) -> String?,
        parent: (Node) -> Node?,
        description: (Node) -> String?,
        title: (Node) -> String?
    ) -> String? {
        var ancestors: [Node] = []
        // The ancestor index of the `AXList` closest to the web area.
        var listIndex: Int?
        var labeled: String?
        var current = focused

        for _ in 0..<maxAncestors {
            let currentRole = role(current)
            if labeled == nil {
                labeled = description(current).flatMap(terminalName) ?? title(current).flatMap(terminalName)
            }
            switch currentRole {
            case "AXList":
                listIndex = ancestors.count
            case "AXWebArea":
                let steps = ancestors.count
                guard steps >= terminalListMinDepth else { return nil }
                if let labeled { return labeled }
                guard let listIndex else { return nil }
                guard steps - listIndex >= terminalListMinDepth else { return nil }
                let searchEnd = min(listIndex + nameSearchSpan, steps)
                if listIndex + 1 < searchEnd {
                    for ancestor in ancestors[(listIndex + 1)..<searchEnd] {
                        if let name = description(ancestor).flatMap(terminalName) ?? title(ancestor).flatMap(terminalName) {
                            return name
                        }
                    }
                }
                return "Terminal"
            case "AXWindow", nil:
                return nil
            default:
                break
            }
            ancestors.append(current)
            guard let next = parent(current) else { return nil }
            current = next
        }
        return nil
    }
}
