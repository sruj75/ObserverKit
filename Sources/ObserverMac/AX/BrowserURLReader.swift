import ApplicationServices
import ObserverCore

/// Reads the page URL of a browser window from Accessibility, as screenpipe's
/// `clicked_window_browser_url` and `extract_browser_url` do, cheapest first:
/// 1. `AXDocument` on the window, if http(s) (Safari, Chrome, Edge).
/// 2. `AXURL` of the first `AXWebArea` below the window, if http(s) (every Chromium browser).
/// 3. A URL-like address-bar value within 5 levels, outside web areas.
///
/// Screenpipe's Arc-only AppleScript tier is not ported: it needs its own Automation grant, and
/// tier 2 already covers Arc.
enum BrowserURLReader {
    /// Every read below the window is capped at `AXElement.metadataTimeout` (screenpipe's
    /// `find_url_in_children`), also when the window comes from a walk.
    static func url(of window: AXElement) -> String? {
        let window = window.withTimeout(AXElement.metadataTimeout)
        if let document = window.string(AXAttribute.document), BrowserURLRules.isHTTPURL(document) {
            return document
        }
        let webArea = AXTreeSearch.firstWebAreaURL(
            from: window,
            role: \.role,
            url: { AXElement.urlString(from: $0.value(AXAttribute.url)) },
            children: \.children
        )
        if case .some(.some(let url)) = webArea, BrowserURLRules.isHTTPURL(url) {
            return url
        }
        return AXTreeSearch.addressBarURL(
            from: window,
            role: \.role,
            value: { $0.string(kAXValueAttribute) },
            children: \.children
        )
    }
}
