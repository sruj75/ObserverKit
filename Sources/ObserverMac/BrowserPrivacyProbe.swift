import AppKit
import Carbon
import Foundation
import ObserverCore
import os

/// Asks Chrome-based browsers which of their windows are incognito, for frames and screenshots: a port of
/// screenpipe's `incognito/macos.rs` query with its permission check.
///
/// - A browser is queried only when Automation permission for it is already granted
///   (`AEDeterminePermissionToAutomateTarget`, never prompting). A grant is remembered for the
///   session; a denial is checked again after 30 s (`AutomationPermissionCache`).
/// - One `BrowserIncognitoCache` is shared under a lock held through the query, so concurrent
///   callers share one `osascript` run. Answers are reused for 2 s; a failed query backs off 30 s.
/// - The query runs `/usr/bin/osascript -e` with the catalog's script and parses its output; a
///   non-zero exit is a failed query. Like screenpipe, it has no timeout of its own.
/// - `requestPermission` is the only place that may prompt; only the menu calls it.
public final class BrowserPrivacyProbe: @unchecked Sendable {
    private let queryLock = NSLock()
    private var cache = BrowserIncognitoCache()
    private let permissions = OSAllocatedUnfairLock(initialState: AutomationPermissionCache())

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "browser-privacy")

    public init() {}

    /// Whether the browser reports the window titled `title` as incognito. False when the app is not
    /// a queryable browser, permission is missing, or the query failed; the title checks in
    /// `PrivacyPolicy.allowsFrame` and `excludedScreenWindows` (and the identifier check for frames)
    /// still apply.
    public func isIncognito(appName: String?, title: String?) -> Bool {
        guard let title, let target = BrowserAutomationTarget.target(forAppName: appName),
              target.appleScriptName != nil, isGranted(bundleID: target.bundleID)
        else { return false }
        queryLock.lock()
        defer { queryLock.unlock() }
        return cache.isIncognito(appName: appName, title: title, now: .now, query: Self.query) == true
    }

    /// Whether Automation permission for `bundleID` is granted, without prompting.
    public func isGranted(bundleID: String) -> Bool {
        let now = ContinuousClock.now
        if let cached = permissions.withLock({ $0.cached(bundleID, now: now) }) { return cached }
        let granted = Self.determinePermission(bundleID: bundleID, ask: false) == noErr
        permissions.withLock { $0.record(bundleID, granted: granted, now: now) }
        return granted
    }

    /// The running browsers that can be queried, each with whether Automation permission is
    /// granted, for the menu's private-window check row. Asks macOS every time (no prompt), so the
    /// row shows a grant or revoke made in System Settings, and records the answer for the frame
    /// gate. Talks to each browser, so call it off the main thread.
    public func runningBrowsers() -> [(browser: BrowserAutomationTarget, granted: Bool)] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        return BrowserAutomationTarget.all
            .filter { $0.appleScriptName != nil && running.contains($0.bundleID.lowercased()) }
            .map { browser in
                let granted = Self.determinePermission(bundleID: browser.bundleID, ask: false) == noErr
                permissions.withLock { $0.record(browser.bundleID, granted: granted, now: .now) }
                return (browser, granted)
            }
    }

    /// What `requestPermission` got.
    public enum RequestOutcome: Sendable, Equatable {
        case granted
        /// Not granted now: the user declined the prompt, or the browser isn't running.
        case notGranted
        /// Denied before, so macOS shows no prompt; only System Settings can change it.
        case deniedEarlier
    }

    /// Asks macOS for Automation permission for `bundleID`, showing its prompt if the user hasn't
    /// answered yet. Blocks while the prompt is up, so it runs off the main thread. The browser
    /// must be running. Only the menu's private-window check row calls this.
    public func requestPermission(bundleID: String) async -> RequestOutcome {
        let outcome = await DispatchQueue.global(qos: .userInitiated).perform { () -> RequestOutcome in
            let current = Self.determinePermission(bundleID: bundleID, ask: false)
            if current == noErr { return .granted }
            if current == OSStatus(errAEEventNotPermitted) { return .deniedEarlier }
            guard current == OSStatus(errAEEventWouldRequireUserConsent) else { return .notGranted }
            return Self.determinePermission(bundleID: bundleID, ask: true) == noErr ? .granted : .notGranted
        }
        permissions.withLock { $0.record(bundleID, granted: outcome == .granted, now: .now) }
        return outcome
    }

    /// `AEDeterminePermissionToAutomateTarget` for any event to the app with `bundleID`:
    /// `noErr` granted, `errAEEventNotPermitted` denied, `errAEEventWouldRequireUserConsent` not
    /// asked yet, `procNotFound` not running.
    static func determinePermission(bundleID: String, ask: Bool) -> OSStatus {
        var address = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), bytes, bytes.count, &address) == noErr else {
            return OSStatus(paramErr)
        }
        defer { AEDisposeDesc(&address) }
        return AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }

    /// Runs the catalog script for the browser with this AppleScript name.
    static func query(appleScriptName: String) -> Set<String>? {
        guard let script = BrowserAutomationTarget.all.first(where: { $0.appleScriptName == appleScriptName })?.script else {
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            logger.error("osascript failed to start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            logger.notice("incognito query for \(appleScriptName, privacy: .public) exited \(process.terminationStatus)")
            return nil
        }
        return BrowserAutomationTarget.parse(String(decoding: output, as: UTF8.self))
    }
}
