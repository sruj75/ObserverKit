import Foundation

/// The app and window a privacy decision is about: the focused one, or the clicked one for clicks.
public struct PrivacyTarget: Sendable, Equatable {
    public var appName: String?
    public var bundleID: String?
    public var pid: Int32?
    public var windowTitle: String?
    /// The window's `AXIdentifier`. Arc and Dia tag private windows here ("bigIncognitoBrowserWindow-…").
    public var windowIdentifier: String?
    /// The browser's own answer, from `BrowserWindowModeCache`. Leave it `.notAsked` when the
    /// browser can't be queried or Automation permission isn't granted.
    public var browserReport: BrowserReport
    /// When the window shows a browser extension page (`isBrowserExtensionURL`): the page title and
    /// the names and values of elements up to two levels inside it.
    public var extensionPageText: [String]
    /// The focused element is a password field (`isPasswordField`). Only meaningful for the focus.
    public var passwordFieldFocused: Bool

    public init(
        appName: String? = nil, bundleID: String? = nil, pid: Int32? = nil, windowTitle: String? = nil,
        windowIdentifier: String? = nil, browserReport: BrowserReport = .notAsked,
        extensionPageText: [String] = [], passwordFieldFocused: Bool = false
    ) {
        self.appName = appName
        self.bundleID = bundleID
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowIdentifier = windowIdentifier
        self.browserReport = browserReport
        self.extensionPageText = extensionPageText
        self.passwordFieldFocused = passwordFieldFocused
    }
}

/// Why a target may or may not be recorded.
public enum PrivacyVerdict: Sendable, Equatable {
    case allowed
    /// The app name, or a browser extension page shown in the window, matches the excluded-app list.
    case excludedApp
    /// An incognito / private browsing window (`isPrivateWindow`).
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

/// The capture-privacy rules. Pure: callers pass in what the system reports.
///
/// The scope follows screenpipe: excluded apps and the observer block everything; private windows
/// block clicks, `window_focus` and frames but not typed text, keys, moves, scrolls or clipboard
/// (screenpipe's focus gate does not check them). See the `capture-privacy` spec.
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

    /// Whether a browser extension page shown in the window names an excluded app, for example
    /// the Bitwarden popup in Chrome.
    public func isExcludedExtensionPage(_ text: [String]) -> Bool {
        text.contains(where: isExcludedApp)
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

    /// Whether the window is private: its `AXIdentifier` contains "incognito" or "private", the
    /// browser reports it private or hasn't answered yet, or its title says so. Screenpipe's
    /// three checks, in its order; counting `.pending` as private is ours.
    public static func isPrivateWindow(_ target: PrivacyTarget) -> Bool {
        if let identifier = target.windowIdentifier?.lowercased(),
           identifier.contains("incognito") || identifier.contains("private") {
            return true
        }
        switch target.browserReport {
        case .privateWindow, .pending: return true
        case .normal, .notAsked: break
        }
        return isPrivateBrowsingTitle(target.windowTitle)
    }

    /// URL schemes of browser extension pages (Chromium, Firefox, Safari, Edge).
    static let extensionSchemes: Set<String> = ["chrome-extension", "moz-extension", "safari-web-extension", "extension"]

    public static func isBrowserExtensionURL(_ url: String?) -> Bool {
        guard let url, let range = url.range(of: "://") else { return false }
        return extensionSchemes.contains(url[..<range.lowerBound].lowercased())
    }

    /// Pasteboard types password managers set on copied secrets (nspasteboard.org).
    static let concealedPasteboardTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]

    /// Whether a `clipboard` event may keep its text: not when the pasteboard is marked concealed
    /// or transient, and not when a password field is focused (a paste into it). Ours; screenpipe
    /// stores such content.
    public func clipboardContentAllowed(focus: PrivacyTarget, pasteboardTypes: [String]) -> Bool {
        !focus.passwordFieldFocused && !pasteboardTypes.contains(where: Self.concealedPasteboardTypes.contains)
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
        if isExcludedApp(target.appName) || isExcludedExtensionPage(target.extensionPageText) { return .excludedApp }
        if Self.isPrivateWindow(target) { return .privateWindow }
        return .allowed
    }

    /// What may be recorded for an event of `type` while `focus` is focused:
    /// - `text`, `key`, `move`, `scroll` and `clipboard` are dropped in an excluded app or the
    ///   observer, and recorded in a private window (screenpipe parity). `text` and `key` are also
    ///   dropped while a password field is focused.
    /// - `window_focus` is a capture checkpoint carrying the focused element's value (for example
    ///   the address bar), so like frames it needs an allowed focus.
    /// - `app_switch` into an excluded app or private window keeps the app name only; into the
    ///   observer it is dropped.
    /// - A click is judged by `clickTarget` (the clicked app and window), not the focus. It is
    ///   dropped when that is unknown or has no window title, because the private-window check
    ///   can't run without one (screenpipe's `MissingWindowTitle`).
    public func decision(for type: EventType, focus: PrivacyTarget, clickTarget: PrivacyTarget? = nil) -> EventPrivacy {
        switch type {
        case .click:
            guard let clickTarget,
                  let title = clickTarget.windowTitle,
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return .drop }
            return verdict(for: clickTarget) == .allowed ? .record : .drop
        case .appSwitch:
            switch verdict(for: focus) {
            case .allowed: return .record
            case .excludedApp, .privateWindow: return .appNameOnly
            case .ownApp: return .drop
            }
        case .windowFocus:
            return verdict(for: focus) == .allowed ? .record : .drop
        case .text, .key:
            return focus.passwordFieldFocused ? .drop : inputDecision(focus)
        case .move, .scroll, .clipboard:
            return inputDecision(focus)
        }
    }

    private func inputDecision(_ focus: PrivacyTarget) -> EventPrivacy {
        switch verdict(for: focus) {
        case .allowed, .privateWindow: .record
        case .excludedApp, .ownApp: .drop
        }
    }

    /// Whether a frame may be captured while `focus` is focused.
    public func allowsFrame(focus: PrivacyTarget) -> Bool {
        verdict(for: focus) == .allowed
    }
}
