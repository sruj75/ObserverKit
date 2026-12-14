import Foundation

/// The app and window a privacy decision is about: the focused one, or the clicked one for clicks.
package struct PrivacyTarget: Sendable, Equatable {
    package var appName: String?
    package var pid: Int32?
    package var windowTitle: String?
    /// The window's `AXIdentifier`. Arc and Dia tag private windows here ("bigIncognitoBrowserWindow-…").
    /// Used for frames only.
    package var windowIdentifier: String?
    /// `BrowserIncognitoCache` answered that this window is incognito. Used for frames only.
    package var browserSaysPrivate: Bool

    package init(
        appName: String? = nil, pid: Int32? = nil, windowTitle: String? = nil,
        windowIdentifier: String? = nil, browserSaysPrivate: Bool = false
    ) {
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowIdentifier = windowIdentifier
        self.browserSaysPrivate = browserSaysPrivate
    }
}

/// The capture-privacy rules. Pure: callers pass in what the system reports.
///
/// - Focus-driven events (`app_switch`, `window_focus`, `text`, `key`, `move`, `scroll`,
///   `clipboard`) are blocked only by the excluded-app list (`allowsFocusEvents`).
/// - Clicks are judged by the clicked app and window title (`allowsClick`).
/// - Frames also check private-window signals and the host process (`allowsFrame`).
///
/// See the `capture-privacy` spec.
package struct PrivacyPolicy: Sendable {
    package static let defaultExcludedApps = [
        "1Password", "Bitwarden", "LastPass", "Dashlane", "KeePassXC", "Keychain Access", "Credential Manager",
    ]

    /// Lowercased, with blank entries removed: an empty substring would match every app.
    private let excludedApps: [String]
    /// The host app's process: its clicks are never recorded, no frame is stored while it is
    /// focused, and its windows never appear in screenshots. Its focus, typing, scroll and
    /// clipboard events are recorded.
    package let ownPID: Int32?

    /// `excludedApps` match case-insensitively by substring of the app name. `ownPID` defaults to
    /// this process, so clicks on the observer are dropped without the caller having to remember it.
    package init(excludedApps: [String] = defaultExcludedApps, ownPID: Int32? = ProcessInfo.processInfo.processIdentifier) {
        self.excludedApps = excludedApps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        self.ownPID = ownPID
    }

    /// False for an excluded app, or when the app name is unknown.
    package func shouldCaptureApp(_ appName: String?) -> Bool {
        guard let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !AppNameMatch.containsAny(appName, of: excludedApps)
    }

    /// Whether `app_switch`, `window_focus`, `text`, `key`, `move`, `scroll` and `clipboard` may be
    /// recorded while `focus` is focused. Private windows are allowed.
    package func allowsFocusEvents(_ focus: PrivacyTarget) -> Bool {
        shouldCaptureApp(focus.appName)
    }

    /// Whether a click may be recorded: not the observer, not an excluded app, a non-blank window
    /// title, and a title without a private-browsing marker. The window identifier and browser
    /// answer are not checked.
    package func allowsClick(_ target: PrivacyTarget) -> Bool {
        if let ownPID, target.pid == ownPID { return false }
        guard shouldCaptureApp(target.appName),
              let title = target.windowTitle,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return !Self.isPrivateBrowsingTitle(title)
    }

    /// Whether a frame may be captured while `focus` is focused. Not for the host app, an excluded
    /// app, or a private window (identifier, browser answer, or title).
    package func allowsFrame(_ focus: PrivacyTarget) -> Bool {
        if let ownPID, focus.pid == ownPID { return false }
        return shouldCaptureApp(focus.appName)
            && !Self.isPrivateWindowIdentifier(focus.windowIdentifier)
            && !focus.browserSaysPrivate
            && !Self.isPrivateBrowsingTitle(focus.windowTitle)
    }

    /// The on-screen windows to leave out of screenshots: every window of `excludedAppPIDs` (the observer
    /// and the excluded apps), and every normal app window (layer 0) that is private, so an
    /// unfocused private window never shows in a whole-display frame. A window is private when its
    /// title has a private-browsing marker or `browserSaysPrivate` answers true; the browser is
    /// asked only when neither already decides. Windows without an id or an owner are skipped.
    package static func excludedScreenWindows(
        _ windows: [ScreenWindow], excludedAppPIDs: Set<Int32>, browserSaysPrivate: (ScreenWindow) -> Bool
    ) -> Set<UInt32> {
        Set(windows
            .filter { $0.id != 0 && !$0.ownerName.isEmpty }
            .filter { window in
                excludedAppPIDs.contains(window.pid)
                    || (window.layer == 0 && (isPrivateBrowsingTitle(window.title) || browserSaysPrivate(window)))
            }
            .map(\.id))
    }

    /// Whether a window `AXIdentifier` marks a private window: it contains "incognito" or
    /// "private", case-insensitively.
    package static func isPrivateWindowIdentifier(_ identifier: String?) -> Bool {
        guard let lower = identifier?.lowercased() else { return false }
        return lower.contains("incognito") || lower.contains("private")
    }

    package static func isPrivateBrowsingTitle(_ title: String?) -> Bool {
        title.map(PrivateBrowsingTitles.contains) ?? false
    }

    /// The role check is case-sensitive; the name check is a case-insensitive substring match.
    /// "pin" also matches names such as "Shipping"; that only loses data.
    package static func isPasswordField(role: String?, name: String?) -> Bool {
        if let role, role == "AXSecureTextField" || role == "PasswordBox" || role.contains("Password") {
            return true
        }
        guard let name else { return false }
        let lower = name.lowercased()
        return passwordNames.contains { lower.contains($0) }
    }

    static let passwordNames = [
        "password", "passwd", "passwort", "contraseña", "mot de passe", "pin",
        "secret", "credential", "passphrase", "master key", "api key", "access token",
    ]
}
