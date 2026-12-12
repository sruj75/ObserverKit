import Foundation

/// The app and window a privacy decision is about: the focused one, or the clicked one for clicks.
public struct PrivacyTarget: Sendable, Equatable {
    public var appName: String?
    public var pid: Int32?
    public var windowTitle: String?
    /// The window's `AXIdentifier`. Arc and Dia tag private windows here ("bigIncognitoBrowserWindow-…").
    /// Used for frames only.
    public var windowIdentifier: String?
    /// `BrowserIncognitoCache` answered that this window is incognito. Used for frames only.
    public var browserSaysPrivate: Bool

    public init(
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

/// The capture-privacy rules, ported from screenpipe. Pure: callers pass in what the system reports.
///
/// - Focus-driven events (`app_switch`, `window_focus`, `text`, `key`, `move`, `scroll`,
///   `clipboard`) are blocked only by the excluded-app list (`allowsFocusEvents`).
/// - Clicks are judged by the clicked app and window title (`allowsClick`).
/// - Frames also check private-window signals (`allowsFrame`).
///
/// See the `capture-privacy` spec.
public struct PrivacyPolicy: Sendable {
    /// Screenpipe's `UiCaptureConfig::default().excluded_apps`.
    public static let defaultExcludedApps = [
        "1Password", "Bitwarden", "LastPass", "Dashlane", "KeePassXC", "Keychain Access", "Credential Manager",
    ]

    /// Lowercased, with blank entries removed: an empty substring would match every app.
    private let excludedApps: [String]
    /// The observer's process: its clicks are never recorded and its windows never captured.
    public let ownPID: Int32?

    /// `excludedApps` match case-insensitively by substring of the app name. `ownPID` defaults to
    /// this process, so clicks on the observer are dropped without the caller having to remember it.
    public init(excludedApps: [String] = defaultExcludedApps, ownPID: Int32? = ProcessInfo.processInfo.processIdentifier) {
        self.excludedApps = excludedApps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        self.ownPID = ownPID
    }

    /// Screenpipe's `should_capture_app`: false for an excluded app, or when the app name is
    /// unknown (screenpipe's `MissingAppName`, and its default `InputFocus` is not allowed).
    public func shouldCaptureApp(_ appName: String?) -> Bool {
        guard let appName, !appName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !AppNameMatch.containsAny(appName, of: excludedApps)
    }

    /// Screenpipe's focus gate (`InputFocus.allowed`): whether `app_switch`, `window_focus`, `text`,
    /// `key`, `move`, `scroll` and `clipboard` may be recorded while `focus` is focused. Private
    /// windows are allowed.
    public func allowsFocusEvents(_ focus: PrivacyTarget) -> Bool {
        shouldCaptureApp(focus.appName)
    }

    /// Screenpipe's `validate_click_preflight` and `validate_click_window_title`, for the clicked
    /// app and window: not the observer, not an excluded app, a non-blank window title, and a title
    /// without a private-browsing marker. The window identifier and browser answer are not checked.
    public func allowsClick(_ target: PrivacyTarget) -> Bool {
        if let ownPID, target.pid == ownPID { return false }
        guard shouldCaptureApp(target.appName),
              let title = target.windowTitle,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return false }
        return !Self.isPrivateBrowsingTitle(title)
    }

    /// Screenpipe's tree-walk skips (`tree/macos.rs`): whether a frame may be captured while
    /// `focus` is focused. Not for an excluded app or a private window (identifier, browser answer,
    /// or title).
    public func allowsFrame(_ focus: PrivacyTarget) -> Bool {
        shouldCaptureApp(focus.appName)
            && !Self.isPrivateWindowIdentifier(focus.windowIdentifier)
            && !focus.browserSaysPrivate
            && !Self.isPrivateBrowsingTitle(focus.windowTitle)
    }

    /// The on-screen windows to leave out of screenshots, a port of screenpipe's
    /// `excluded_sck_window_ids_from_cg_windows`: every window of `excludedAppPIDs` (the observer
    /// and the excluded apps), and every normal app window (layer 0) that is private, so an
    /// unfocused private window never shows in a whole-display frame. A window is private when its
    /// title has a private-browsing marker or `browserSaysPrivate` answers true; the browser is
    /// asked only when neither already decides. Windows without an id or an owner are skipped.
    public static func excludedScreenWindows(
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
    /// "private", case-insensitively (screenpipe's Arc check).
    public static func isPrivateWindowIdentifier(_ identifier: String?) -> Bool {
        guard let lower = identifier?.lowercased() else { return false }
        return lower.contains("incognito") || lower.contains("private")
    }

    /// Whether a window title indicates incognito / private browsing (screenpipe's `is_title_private`).
    public static func isPrivateBrowsingTitle(_ title: String?) -> Bool {
        title.map(PrivateBrowsingTitles.contains) ?? false
    }

    /// Screenpipe's `is_password_field`. The role check is case-sensitive; the name check is a
    /// case-insensitive substring match. Like screenpipe, "pin" also matches names such as
    /// "Shipping"; that only loses data, and the spec asks for screenpipe's list.
    public static func isPasswordField(role: String?, name: String?) -> Bool {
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
