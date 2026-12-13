import Foundation

/// A macOS browser that can be asked over AppleScript which of its windows are incognito.
///
/// Arc is listed without an AppleScript name (its bridge is broken; its private windows are found
/// by `AXIdentifier`). Dia, Safari and Firefox are not listed; the identifier and title checks
/// cover them.
package struct BrowserAutomationTarget: Sendable, Equatable {
    package let name: String
    /// Lowercase app names that resolve to this browser.
    package let aliases: [String]
    package let bundleID: String
    /// The name used in `tell application "…"`, or nil when the browser can't be queried.
    package let appleScriptName: String?

    package static let all: [BrowserAutomationTarget] = [
        BrowserAutomationTarget(name: "Arc", aliases: ["arc"], bundleID: "company.thebrowser.Browser", appleScriptName: nil),
        BrowserAutomationTarget(name: "Google Chrome", aliases: ["google chrome", "chrome"], bundleID: "com.google.Chrome", appleScriptName: "Google Chrome"),
        BrowserAutomationTarget(name: "Brave Browser", aliases: ["brave browser", "brave"], bundleID: "com.brave.Browser", appleScriptName: "Brave Browser"),
        BrowserAutomationTarget(name: "Microsoft Edge", aliases: ["microsoft edge", "edge"], bundleID: "com.microsoft.edgemac", appleScriptName: "Microsoft Edge"),
        BrowserAutomationTarget(name: "Vivaldi", aliases: ["vivaldi"], bundleID: "com.vivaldi.Vivaldi", appleScriptName: "Vivaldi"),
        BrowserAutomationTarget(name: "Opera", aliases: ["opera"], bundleID: "com.operasoftware.Opera", appleScriptName: "Opera"),
        BrowserAutomationTarget(name: "Chromium", aliases: ["chromium"], bundleID: "org.chromium.Chromium", appleScriptName: "Chromium"),
    ]

    /// The app name equals an alias, or starts with one followed by a space ("Microsoft Edge
    /// Helper"), case-insensitively.
    package static func target(forAppName appName: String?) -> BrowserAutomationTarget? {
        guard let appName else { return nil }
        return all.first { AppNameMatch.isNamed(appName, anyOf: $0.aliases) }
    }

    /// The script for `osascript -e`: the names of every incognito window joined by "~~~", "none",
    /// or "not_running". Nil when the browser can't be queried.
    package var script: String? {
        guard let name = appleScriptName else { return nil }
        return """
        if application "\(name)" is running then
            tell application "\(name)"
                set result_list to ""
                repeat with w in every window
                    set dominated to false
                    try
                        if mode of w is "incognito" then set dominated to true
                    end try
                    if not dominated then
                        try
                            if incognito of w then set dominated to true
                        end try
                    end if
                    if dominated then
                        if result_list is "" then
                            set result_list to name of w
                        else
                            set result_list to result_list & "~~~" & name of w
                        end if
                    end if
                end repeat
                if result_list is "" then return "none"
                return result_list
            end tell
        else
            return "not_running"
        end if
        """
    }

    /// Parses `script`'s trimmed output into the incognito window titles: nil for "not_running"
    /// (a failed query), an empty set for "none".
    package static func parse(_ output: String) -> Set<String>? {
        switch output.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "not_running": return nil
        case "none": return []
        case let titles: return Set(titles.components(separatedBy: "~~~"))
        }
    }
}

/// Whether the private-window check can ask the running Chrome-based browsers, from each one's
/// Automation grant.
package enum BrowserCheckState: Sendable, Equatable {
    /// No Chrome-based browser is running, so macOS can't be asked (the target must be running).
    case noBrowserRunning
    case allowed
    /// At least one running browser has not granted permission; these are the ones to ask.
    case needsPermission(bundleIDs: [String])

    package init(browsers: [(browser: BrowserAutomationTarget, granted: Bool)]) {
        let missing = browsers.filter { !$0.granted }.map(\.browser.bundleID)
        if browsers.isEmpty {
            self = .noBrowserRunning
        } else if missing.isEmpty {
            self = .allowed
        } else {
            self = .needsPermission(bundleIDs: missing)
        }
    }
}

/// The incognito titles each browser last reported. Pure: the caller passes the time and the
/// query. The adapter shares one cache and holds a lock through the query.
///
/// An answer is reused for 2 s; a failed query (nil) is not retried for 30 s. A window is incognito
/// when its title is exactly one of the reported titles. A negative answer is not final: the title
/// check in `PrivacyPolicy.allowsFrame` still applies.
package struct BrowserIncognitoCache: Sendable {
    package static let successTTL: Duration = .seconds(2)
    package static let failureBackoff: Duration = .seconds(30)

    private struct Entry: Sendable {
        var incognitoTitles: Set<String>?
        var storedAt: ContinuousClock.Instant
    }

    private var entries: [String: Entry] = [:]

    package init() {}

    /// Whether the browser says the window titled `title` is incognito. Nil when the app is not a
    /// queryable browser or its last query failed. `query` gets the AppleScript name, runs
    /// `BrowserAutomationTarget.script`, and returns `parse` of its output (nil on any failure).
    package mutating func isIncognito(
        appName: String?, title: String, now: ContinuousClock.Instant, query: (String) -> Set<String>?
    ) -> Bool? {
        guard let target = BrowserAutomationTarget.target(forAppName: appName),
              let appleScriptName = target.appleScriptName
        else { return nil }
        let key = target.bundleID.lowercased()

        if let entry = entries[key] {
            let ttl = entry.incognitoTitles == nil ? Self.failureBackoff : Self.successTTL
            if now - entry.storedAt < ttl {
                return entry.incognitoTitles.map { $0.contains(title) }
            }
        }

        let titles = query(appleScriptName)
        entries[key] = Entry(incognitoTitles: titles, storedAt: now)
        return titles.map { $0.contains(title) }
    }
}
