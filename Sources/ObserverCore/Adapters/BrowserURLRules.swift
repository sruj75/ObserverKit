/// Which apps are browsers and which strings are URLs, for browser-URL lookups.
public enum BrowserURLRules {
    /// Screenpipe's `BROWSER_NAMES` (`url_filter.rs`), matched as case-insensitive substrings.
    public static let browserNames = [
        "chrome", "chromium", "firefox", "safari", "edge", "brave", "arc", "vivaldi", "opera", "zen",
        "comet", "epiphany", "helium",
    ]

    /// Screenpipe's `is_known_browser`: the app name contains a browser name, ignoring case. Only
    /// these apps get a URL lookup, which keeps its AX reads off slow native apps.
    public static func isKnownBrowser(_ appName: String) -> Bool {
        let lower = appName.lowercased()
        return browserNames.contains { lower.contains($0) }
    }

    /// Screenpipe's `is_http_url`, applied to `AXDocument` and `AXWebArea` URLs.
    public static func isHTTPURL(_ url: String) -> Bool {
        url.hasPrefix("http://") || url.hasPrefix("https://")
    }

    /// Screenpipe's `looks_like_url`, for address-bar text: no spaces, and an http(s) scheme or a
    /// dot that isn't leading in more than 4 characters.
    public static func looksLikeURL(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return false }
        return trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://")
            || (trimmed.contains(".") && !trimmed.hasPrefix(".") && trimmed.utf8.count > 4)
    }
}
