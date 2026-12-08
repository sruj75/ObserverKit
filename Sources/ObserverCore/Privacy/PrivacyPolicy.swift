import Foundation

/// The app and window a privacy decision is about: the focused one, or the clicked one for clicks.
public struct PrivacyTarget: Sendable, Equatable {
    public var appName: String?
    public var bundleID: String?
    public var pid: Int32?
    public var windowTitle: String?

    public init(appName: String? = nil, bundleID: String? = nil, pid: Int32? = nil, windowTitle: String? = nil) {
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.windowTitle = windowTitle
    }
}

/// Why a target may or may not be recorded.
public enum PrivacyVerdict: Sendable, Equatable {
    case allowed
    /// The app name matches the excluded-app list.
    case excludedApp
    /// The window title indicates incognito / private browsing.
    case privateWindow
    /// The observer itself.
    case ownApp
}

/// What may be recorded for one event.
public enum EventPrivacy: Sendable, Equatable {
    case record
    /// `app_switch` into an excluded app or private window: the app name only, with no window
    /// title, URL, element or frame.
    case appNameOnly
    case drop
}

/// The capture-privacy rules that depend only on app and window identity, and the password-field
/// test. Pure: callers pass in what the system reports.
public struct PrivacyPolicy: Sendable {
    public static let defaultExcludedApps = [
        "1Password", "Bitwarden", "LastPass", "Dashlane", "KeePassXC", "Keychain Access", "Passwords",
    ]
    public static let observerBundleID = "com.neuroprod.observer"

    /// Lowercased, with blank entries removed: an empty substring would match every app.
    private let excludedApps: [String]
    private let ownBundleID: String?
    private let ownPID: Int32?

    /// `excludedApps` match case-insensitively by substring of the app name. The observer is
    /// recognized by bundle id or pid; pass `ownPID: ProcessInfo.processInfo.processIdentifier`.
    public init(excludedApps: [String] = defaultExcludedApps, ownBundleID: String? = observerBundleID, ownPID: Int32? = nil) {
        self.excludedApps = excludedApps
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        self.ownBundleID = ownBundleID
        self.ownPID = ownPID
    }

    public func isExcludedApp(_ appName: String?) -> Bool {
        guard let appName else { return false }
        let lower = appName.lowercased()
        return excludedApps.contains { lower.contains($0) }
    }

    public func isOwnApp(_ target: PrivacyTarget) -> Bool {
        if let ownBundleID, target.bundleID == ownBundleID { return true }
        if let ownPID, target.pid == ownPID { return true }
        return false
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

    /// The most restrictive verdict that applies: own app, then excluded app, then private window.
    public func verdict(for target: PrivacyTarget) -> PrivacyVerdict {
        if isOwnApp(target) { return .ownApp }
        if isExcludedApp(target.appName) { return .excludedApp }
        if Self.isPrivateBrowsingTitle(target.windowTitle) { return .privateWindow }
        return .allowed
    }

    /// What may be recorded for an event of `type` while `focus` is focused:
    /// - `text`, `key`, `move`, `scroll`, `clipboard` and `window_focus` (which carries the title)
    ///   are dropped unless the focus is allowed.
    /// - `app_switch` into an excluded app or private window keeps the app name only; into the
    ///   observer it is dropped.
    /// - A click is judged by `clickTarget` (the clicked app and window), not the focus, and is
    ///   dropped when that is unknown.
    public func decision(for type: EventType, focus: PrivacyTarget, clickTarget: PrivacyTarget? = nil) -> EventPrivacy {
        switch type {
        case .click:
            guard let clickTarget else { return .drop }
            return verdict(for: clickTarget) == .allowed ? .record : .drop
        case .appSwitch:
            switch verdict(for: focus) {
            case .allowed: return .record
            case .excludedApp, .privateWindow: return .appNameOnly
            case .ownApp: return .drop
            }
        case .windowFocus, .text, .key, .move, .scroll, .clipboard:
            return verdict(for: focus) == .allowed ? .record : .drop
        }
    }

    /// Whether a frame may be captured while `focus` is focused.
    public func allowsFrame(focus: PrivacyTarget) -> Bool {
        verdict(for: focus) == .allowed
    }
}
