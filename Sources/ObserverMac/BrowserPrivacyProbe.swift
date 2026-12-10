import AppKit
import Carbon
import Foundation
import ObserverCore
import os

/// Asks Chrome-based browsers which of their windows are incognito, for frames: a port of
/// screenpipe's `incognito/macos.rs` query with its permission check.
///
/// - A browser is queried only when Automation permission for it is already granted
///   (`AEDeterminePermissionToAutomateTarget`, never prompting). A grant is remembered for the
///   session; a denial is checked again after 30 s (`AutomationPermissionCache`).
/// - One `BrowserIncognitoCache` is shared under a lock held through the query, so concurrent
///   callers share one `osascript` run. Answers are reused for 2 s; a failed query backs off 30 s.
/// - The query runs `/usr/bin/osascript -e` with the catalog's script and parses its output; a
///   non-zero exit is a failed query. Like screenpipe, it has no timeout of its own.
/// - `requestPermission` is the only place that may prompt; the menu calls it.
public final class BrowserPrivacyProbe: @unchecked Sendable {
    private let queryLock = NSLock()
    private var cache = BrowserIncognitoCache()
    private let permissions = OSAllocatedUnfairLock(initialState: AutomationPermissionCache())

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "browser-privacy")

    public init() {}

    /// Whether the browser reports the window titled `title` as incognito. False when the app is not
    /// a queryable browser, permission is missing, or the query failed; the identifier and title
    /// checks in `PrivacyPolicy.allowsFrame` still apply.
    public func isIncognito(appName: String?, title: String?) -> Bool {
        guard let title, let target = BrowserAutomationTarget.target(forAppName: appName),
              target.appleScriptName != nil, isGranted(bundleID: target.bundleID)
        else { return false }
        queryLock.lock()
        defer { queryLock.unlock() }
        return cache.isIncognito(appName: appName, title: title, now: Date(), query: Self.query) == true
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
    /// granted, for the menu's private-window check row.
    public func runningBrowsers() -> [(browser: BrowserAutomationTarget, granted: Bool)] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
        return BrowserAutomationTarget.all
            .filter { $0.appleScriptName != nil && running.contains($0.bundleID.lowercased()) }
            .map { ($0, isGranted(bundleID: $0.bundleID)) }
    }

    /// Asks macOS for Automation permission for `bundleID`, showing its prompt if the user hasn't
    /// answered yet. Blocks while the prompt is up, so it runs off the main thread. The browser
    /// must be running.
    public func requestPermission(bundleID: String) async -> Bool {
        let status = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: Self.determinePermission(bundleID: bundleID, ask: true))
            }
        }
        let granted = status == noErr
        permissions.withLock { $0.record(bundleID, granted: granted, now: .now) }
        return granted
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
