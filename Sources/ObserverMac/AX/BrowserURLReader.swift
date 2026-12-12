import ApplicationServices
import ObserverCore

/// Reads the page URL of a browser window from Accessibility, cheapest first:
/// 1. `AXDocument` on the window, if http(s) (Safari, Chrome, Edge).
/// 2. `AXURL` of the first `AXWebArea` below the window, if http(s) (every Chromium browser).
/// 3. A URL-like address-bar value within 5 levels, outside web areas.
///
/// Arc needs no AppleScript lookup, which would take its own Automation grant: step 2 covers it.
enum BrowserURLReader {
    /// Every read below the window is capped at `AXElement.metadataTimeout`, also when the window
    /// comes from a walk.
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
