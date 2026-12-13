/// Which apps are browsers and which strings are URLs, for browser-URL lookups.
public enum BrowserURLRules {
    /// Matched as case-insensitive substrings.
    public static let browserNames = [
        "chrome", "chromium", "firefox", "safari", "edge", "brave", "arc", "vivaldi", "opera", "zen",
        "comet", "epiphany", "helium",
    ]

    /// Only these apps get a URL lookup, which keeps its AX reads off slow native apps.
    public static func isKnownBrowser(_ appName: String) -> Bool {
        AppNameMatch.containsAny(appName, of: browserNames)
    }

    /// Applied to `AXDocument` and `AXWebArea` URLs.
    public static func isHTTPURL(_ url: String) -> Bool {
        url.hasPrefix("http://") || url.hasPrefix("https://")
    }

    /// For address-bar text: no spaces, and an http(s) scheme or a dot that isn't leading in more
    /// than 4 characters.
    public static func looksLikeURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            || (trimmed.contains(".") && !trimmed.hasPrefix(".") && trimmed.utf8.count > 4)
    }
}
