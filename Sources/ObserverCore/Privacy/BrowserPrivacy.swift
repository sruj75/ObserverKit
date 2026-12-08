import Foundation

/// What a Chrome-based browser said about a window when asked over AppleScript.
public enum BrowserReport: Sendable, Equatable {
    /// Not asked: not a queryable browser, no Automation permission, or the last query failed.
    /// The window-identifier and title checks decide.
    case notAsked
    /// Asked, but no answer yet for this window title. Counts as private (fails closed).
    case pending
    case normal
    case privateWindow
}

/// A browser that reports its incognito windows over AppleScript: screenpipe's
/// `MACOS_BROWSER_AUTOMATION_TARGETS` entries that have an AppleScript name.
///
/// Arc, Dia, Safari and Firefox expose no incognito property, so they rely on the window
/// identifier and title checks.
public struct BrowserAutomationTarget: Sendable, Equatable {
    public let bundleID: String
    /// The name used in `tell application "…"`.
    public let appleScriptName: String

    public static let all: [BrowserAutomationTarget] = [
        BrowserAutomationTarget(bundleID: "com.google.Chrome", appleScriptName: "Google Chrome"),
        BrowserAutomationTarget(bundleID: "com.brave.Browser", appleScriptName: "Brave Browser"),
        BrowserAutomationTarget(bundleID: "com.microsoft.edgemac", appleScriptName: "Microsoft Edge"),
        BrowserAutomationTarget(bundleID: "com.vivaldi.Vivaldi", appleScriptName: "Vivaldi"),
        BrowserAutomationTarget(bundleID: "com.operasoftware.Opera", appleScriptName: "Opera"),
        BrowserAutomationTarget(bundleID: "org.chromium.Chromium", appleScriptName: "Chromium"),
    ]

    public static func target(forBundleID bundleID: String?) -> BrowserAutomationTarget? {
        guard let bundleID else { return nil }
        return all.first { $0.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
    }

    /// The script `osascript -e` runs: every window's incognito flag and name. A window counts as
    /// incognito when `mode` is "incognito" or its `incognito` property is true (screenpipe's checks).
    /// Output is "ok", then one record per window ("1"/"0", unit separator, name), each ended by a
    /// record separator; or "not_running".
    public var script: String {
        let name = appleScriptName.replacingOccurrences(of: "\"", with: "\\\"")
        return """
        if application "\(name)" is running then
            with timeout of 1 second
                tell application "\(name)"
                    set rs to character id 30
                    set us to character id 31
                    set out to "ok" & rs
                    repeat with w in every window
                        set isPrivate to false
                        try
                            if mode of w is "incognito" then set isPrivate to true
                        end try
                        if not isPrivate then
                            try
                                if incognito of w then set isPrivate to true
                            end try
                        end if
                        if isPrivate then
                            set flag to "1"
                        else
                            set flag to "0"
                        end if
                        set out to out & flag & us & (name of w) & rs
                    end repeat
                    return out
                end tell
            end timeout
        else
            return "not_running"
        end if
        """
    }

    static let recordSeparator: Character = "\u{1E}"
    static let unitSeparator: Character = "\u{1F}"

    /// Parses `script`'s output into window title → incognito. Returns nil for "not_running" or
    /// malformed output, which the caller records as a failed query. A title shared by several
    /// windows is private if any of them is.
    public static func parse(_ output: String) -> [String: Bool]? {
        let header = "ok\(recordSeparator)"
        let body = output.trimmingCharacters(in: .newlines)
        guard body.hasPrefix(header) else { return nil }
        var records = body.dropFirst(header.count).split(separator: recordSeparator, omittingEmptySubsequences: false)
        if records.last == "" { records.removeLast() }

        var modes: [String: Bool] = [:]
        for record in records {
            let fields = record.split(separator: unitSeparator, maxSplits: 1, omittingEmptySubsequences: false)
            guard fields.count == 2, fields[0] == "0" || fields[0] == "1" else { return nil }
            modes[String(fields[1]), default: false] = modes[String(fields[1]), default: false] || fields[0] == "1"
        }
        return modes
    }
}

/// The latest answer from each Chrome-based browser, and when to ask again. Pure: the caller
/// passes the times, runs the query when told to, and hands the result back with `record`.
///
/// - An answer is trusted only if its query started at or after `since`, the moment the window got
///   its current title. Titles are not window identities ("New Tab" can be normal or incognito),
///   so an older answer is not reused.
/// - Without a trusted answer the window is `.pending` and one query is requested. Pending counts
///   as private; the Recorder holds clicks, `window_focus` and frames until the answer arrives.
/// - A query that fails, or doesn't report back within `queryTimeout`, makes the browser
///   `.notAsked` for `failureBackoff` (screenpipe's 30 s), so the identifier and title checks
///   decide. A title the last answer called private stays private during the backoff.
/// - A trusted answer that doesn't list the title (AX and AppleScript titles can differ) is
///   `.normal`, and the title check decides.
public struct BrowserWindowModeCache: Sendable {
    public static let failureBackoff: TimeInterval = 30
    /// Covers the script's own 1 s AppleScript timeout plus process start-up.
    public static let queryTimeout: TimeInterval = 2

    private struct Answer: Sendable {
        var modes: [String: Bool]
        var queryStartedAt: Date
    }

    private var answers: [String: Answer] = [:]
    private var failedAt: [String: Date] = [:]
    private var queryStartedAt: [String: Date] = [:]

    public init() {}

    /// The browser's report for the window titled `title`, which has had that title since `since`
    /// (use the event time when unknown). When `startQuery` is true the caller must run the query
    /// and call `record`; no other query is requested until then or until it times out.
    public mutating func report(bundleID: String, title: String?, since: Date, now: Date) -> (report: BrowserReport, startQuery: Bool) {
        if let started = queryStartedAt[bundleID], now.timeIntervalSince(started) >= Self.queryTimeout {
            queryStartedAt[bundleID] = nil
            failedAt[bundleID] = now
        }

        let answer = answers[bundleID]
        let lastKnownPrivate = answer.flatMap { Self.mode(of: title ?? "", in: $0.modes) } == true
        if let answer, answer.queryStartedAt >= since {
            return (lastKnownPrivate ? .privateWindow : .normal, false)
        }
        if let failed = failedAt[bundleID] {
            if now.timeIntervalSince(failed) < Self.failureBackoff {
                return (lastKnownPrivate ? .privateWindow : .notAsked, false)
            }
            failedAt[bundleID] = nil
        }
        guard queryStartedAt[bundleID] == nil else { return (.pending, false) }
        queryStartedAt[bundleID] = now
        return (.pending, true)
    }

    /// Records the outcome of the query `report` asked for: the parsed modes, or nil if it failed,
    /// timed out, or the output was malformed. An answer arriving after `queryTimeout` is ignored.
    public mutating func record(bundleID: String, modes: [String: Bool]?, now: Date) {
        guard let started = queryStartedAt.removeValue(forKey: bundleID) else { return }
        guard let modes else {
            failedAt[bundleID] = now
            return
        }
        answers[bundleID] = Answer(modes: modes, queryStartedAt: started)
    }

    /// The mode of the window whose AX title is `title`: AppleScript's `name of window` equals it,
    /// or the AX title adds a " - …" or " — …" suffix (such as " - Google Chrome"). Private if any
    /// matching window is; nil when none matches.
    static func mode(of title: String, in modes: [String: Bool]) -> Bool? {
        var found: Bool?
        for (name, isPrivate) in modes
        where title == name || title.hasPrefix(name + " - ") || title.hasPrefix(name + " — ") {
            if isPrivate { return true }
            found = false
        }
        return found
    }
}
