import Testing
@testable import ObserverCore

@Suite struct ExcludedAppTests {
    private let policy = PrivacyPolicy()

    @Test(arguments: PrivacyPolicy.defaultExcludedApps)
    func defaultListMatches(app: String) {
        #expect(policy.isExcludedApp(app))
        #expect(policy.isExcludedApp(app.uppercased()))
    }

    @Test(arguments: ["1Password 8", "1password", "bitwarden", "KeePassXC Beta", "Apple Passwords"])
    func matchesCaseInsensitiveSubstring(app: String) {
        #expect(policy.isExcludedApp(app))
    }

    @Test(arguments: ["Passwordless Demo", "Pass", "Notes", "Keychain", "Safari", "Dash", ""])
    func lookalikesAreNotExcluded(app: String) {
        #expect(!policy.isExcludedApp(app))
    }

    @Test func nilNameIsNotExcluded() {
        #expect(!policy.isExcludedApp(nil))
    }

    @Test func customListReplacesDefaults() {
        let custom = PrivacyPolicy(excludedApps: ["Signal"])
        #expect(custom.isExcludedApp("signal"))
        #expect(!custom.isExcludedApp("1Password"))
    }

    /// An empty substring would match every app; blank entries from `defaults write` are ignored.
    @Test func blankEntriesExcludeNothing() {
        let custom = PrivacyPolicy(excludedApps: ["", "  ", " Signal "])
        #expect(!custom.isExcludedApp("Notes"))
        #expect(custom.isExcludedApp("Signal"))
    }
}

/// Ports of screenpipe's `incognito/titles.rs` tests.
@Suite struct PrivateBrowsingTitleTests {
    @Test(arguments: [
        "New Tab - Google Chrome (Incognito)",
        "Mozilla Firefox (Private Browsing)",
        "Bing - InPrivate - Microsoft Edge",
        "New Tab - Brave Private",
        "Safari — Private Window",
        "Start Page - Private",
        "Neuer Tab - Google Chrome (Inkognito)",
        "Startseite — Firefox (Privater Modus)",
        "Accueil — Firefox (Navigation privée)",
        "Nueva pestaña - Google Chrome (Incógnito)",
        "Firefox (Navegación privada)",
        "新しいタブ - Google Chrome (シークレット)",
        "Firefox (プライベートブラウジング)",
        "新标签页 - Google Chrome (无痕模式)",
        "Firefox (隐私浏览)",
        "새 탭 - Chrome (시크릿 모드)",
        "Новая вкладка — Google Chrome (Инкогнито)",
        "Firefox (Приватное окно)",
        "INCOGNITO - Chrome",
        "PRIVATE BROWSING - Firefox",
        "INPRIVATE - Edge",
        "Some Page (Incognito)",
        "(InPrivate) Bing",
        "Some Page (Private Browsing)",
    ])
    func privateTitles(title: String) {
        #expect(PrivacyPolicy.isPrivateBrowsingTitle(title))
    }

    @Test(arguments: [
        "GitHub - Google Chrome",
        "Reddit - Mozilla Firefox",
        "Apple",
        "",
        "   ",
        "Untitled - TextEdit",
        "Private API docs - Chrome",
        "Secret Santa Planning - Firefox",
        "Enter Password - Chrome",
        "My Private Repository - GitHub",
    ])
    func normalTitles(title: String) {
        #expect(!PrivacyPolicy.isPrivateBrowsingTitle(title))
    }

    @Test func nilTitleIsNotPrivate() {
        #expect(!PrivacyPolicy.isPrivateBrowsingTitle(nil))
    }
}

@Suite struct PasswordFieldTests {
    /// Screenpipe's `test_password_field_detection`.
    @Test func screenpipeCases() {
        #expect(PrivacyPolicy.isPasswordField(role: "AXSecureTextField", name: nil))
        #expect(PrivacyPolicy.isPasswordField(role: "PasswordBox", name: nil))
        #expect(PrivacyPolicy.isPasswordField(role: nil, name: "Enter Password"))
        #expect(PrivacyPolicy.isPasswordField(role: nil, name: "API Key"))
        #expect(!PrivacyPolicy.isPasswordField(role: "AXTextField", name: "Email"))
    }

    @Test(arguments: ["AXSecureTextField", "PasswordBox", "AXPasswordField", "WebPasswordInput"])
    func passwordRoles(role: String) {
        #expect(PrivacyPolicy.isPasswordField(role: role, name: nil))
    }

    /// The role check is case-sensitive, as in screenpipe.
    @Test func roleCheckIsCaseSensitive() {
        #expect(!PrivacyPolicy.isPasswordField(role: "AXpasswordish", name: nil))
    }

    @Test(arguments: PrivacyPolicy.passwordNames)
    func everyListedNameMatches(name: String) {
        #expect(PrivacyPolicy.isPasswordField(role: "AXTextField", name: name))
        #expect(PrivacyPolicy.isPasswordField(role: "AXTextField", name: "Your \(name.uppercased()) here"))
    }

    @Test(arguments: ["Contraseña", "Mot de passe", "Passwort", "Access Token", "Master Key"])
    func localizedAndMultiWordNames(name: String) {
        #expect(PrivacyPolicy.isPasswordField(role: "AXTextField", name: name))
    }

    @Test(arguments: ["Email", "Search", "Username", "Pass", "Key", "Token", "Api", "Message"])
    func ordinaryFieldsAreNotPasswords(name: String) {
        #expect(!PrivacyPolicy.isPasswordField(role: "AXTextField", name: name))
    }

    /// "pin" is a plain substring in screenpipe's list, so this over-matches; it only loses data.
    @Test func pinSubstringOverMatchesLikeScreenpipe() {
        #expect(PrivacyPolicy.isPasswordField(role: "AXTextField", name: "Shipping address"))
    }

    @Test func noRoleOrName() {
        #expect(!PrivacyPolicy.isPasswordField(role: nil, name: nil))
    }

    @Test func passwordFieldKeepsOnlyRoleAndBounds() {
        let bounds = ElementBounds(x: 1, y: 2, width: 3, height: 4)
        let element = ElementContext.passwordField(role: "AXSecureTextField", bounds: bounds)
        #expect(element.role == "AXSecureTextField")
        #expect(element.name == "[password field]")
        #expect(element.bounds == bounds)
        #expect(element.value == nil)
        #expect(element.description == nil)
        #expect(element.ancestors.isEmpty)
    }
}

@Suite struct PrivacyVerdictTests {
    private let policy = PrivacyPolicy(ownPID: 4242)

    private let normal = PrivacyTarget(appName: "Safari", bundleID: "com.apple.Safari", pid: 10, windowTitle: "Apple")
    private let excluded = PrivacyTarget(appName: "1Password", pid: 11, windowTitle: "Vault")
    private let incognito = PrivacyTarget(appName: "Google Chrome", pid: 12, windowTitle: "New Tab - Google Chrome (Incognito)")
    private let ownByBundle = PrivacyTarget(appName: "Neuroprod Observer", bundleID: "com.neuroprod.observer", pid: 99)
    private let ownByPID = PrivacyTarget(appName: "NeuroprodObserver", pid: 4242)

    @Test func verdicts() {
        #expect(policy.verdict(for: normal) == .allowed)
        #expect(policy.verdict(for: excluded) == .excludedApp)
        #expect(policy.verdict(for: incognito) == .privateWindow)
        #expect(policy.verdict(for: ownByBundle) == .ownApp)
        #expect(policy.verdict(for: ownByPID) == .ownApp)
        #expect(policy.verdict(for: PrivacyTarget()) == .allowed)
    }

    @Test func ownAppNeedsAMatchingIdentity() {
        let noIdentity = PrivacyPolicy(ownBundleID: nil, ownPID: nil)
        #expect(noIdentity.verdict(for: ownByBundle) == .allowed)
        #expect(!policy.isOwnApp(PrivacyTarget(bundleID: "com.neuroprod.observer.helper", pid: 1)))
    }

    @Test func precedenceIsOwnThenExcludedThenPrivate() {
        let all = PrivacyTarget(appName: "1Password", bundleID: "com.neuroprod.observer", windowTitle: "(Incognito)")
        #expect(policy.verdict(for: all) == .ownApp)
        let excludedAndPrivate = PrivacyTarget(appName: "Bitwarden", windowTitle: "Private Browsing")
        #expect(policy.verdict(for: excludedAndPrivate) == .excludedApp)
    }

    /// Screenpipe parity: private windows don't block input; excluded apps and the observer do.
    @Test(arguments: [EventType.text, .key, .move, .scroll, .clipboard])
    func inputTypes(type: EventType) {
        #expect(policy.decision(for: type, focus: normal) == .record)
        #expect(policy.decision(for: type, focus: incognito) == .record)
        #expect(policy.decision(for: type, focus: excluded) == .drop)
        #expect(policy.decision(for: type, focus: ownByBundle) == .drop)
    }

    /// `window_focus` carries the title, so a private window blocks it.
    @Test func windowFocus() {
        #expect(policy.decision(for: .windowFocus, focus: normal) == .record)
        #expect(policy.decision(for: .windowFocus, focus: incognito) == .drop)
        #expect(policy.decision(for: .windowFocus, focus: excluded) == .drop)
        #expect(policy.decision(for: .windowFocus, focus: ownByBundle) == .drop)
    }

    @Test(arguments: [EventType.text, .key])
    func passwordFocusBlocksTyping(type: EventType) {
        var focus = normal
        focus.passwordFieldFocused = true
        #expect(policy.decision(for: type, focus: focus) == .drop)
        focus.windowTitle = "New Tab (Incognito)"
        #expect(policy.decision(for: type, focus: focus) == .drop)
    }

    @Test(arguments: [EventType.move, .scroll, .clipboard, .windowFocus, .appSwitch])
    func passwordFocusLeavesOtherTypes(type: EventType) {
        var focus = normal
        focus.passwordFieldFocused = true
        #expect(policy.decision(for: type, focus: focus) == .record)
    }

    /// Screenpipe's `MissingWindowTitle`: without a title the private-window check can't run.
    @Test(arguments: [nil, "", "   ", "\n"] as [String?])
    func clicksWithoutAWindowTitleAreDropped(title: String?) {
        let target = PrivacyTarget(appName: "Finder", pid: 20, windowTitle: title)
        #expect(policy.decision(for: .click, focus: normal, clickTarget: target) == .drop)
    }

    /// An excluded app or private window keeps an `app_switch` with the name only; the observer gets none.
    @Test func appSwitch() {
        #expect(policy.decision(for: .appSwitch, focus: normal) == .record)
        #expect(policy.decision(for: .appSwitch, focus: excluded) == .appNameOnly)
        #expect(policy.decision(for: .appSwitch, focus: incognito) == .appNameOnly)
        #expect(policy.decision(for: .appSwitch, focus: ownByBundle) == .drop)
        #expect(policy.decision(for: .appSwitch, focus: ownByPID) == .drop)
    }

    /// Clicks are judged by the clicked app and window, not the focused one.
    @Test func clicksUseTheClickTarget() {
        #expect(policy.decision(for: .click, focus: normal, clickTarget: normal) == .record)
        #expect(policy.decision(for: .click, focus: normal, clickTarget: excluded) == .drop)
        #expect(policy.decision(for: .click, focus: normal, clickTarget: incognito) == .drop)
        #expect(policy.decision(for: .click, focus: normal, clickTarget: ownByPID) == .drop)
        #expect(policy.decision(for: .click, focus: excluded, clickTarget: normal) == .record)
        #expect(policy.decision(for: .click, focus: normal, clickTarget: nil) == .drop)
    }

    @Test func framesNeedAnAllowedFocus() {
        #expect(policy.allowsFrame(focus: normal))
        #expect(!policy.allowsFrame(focus: excluded))
        #expect(!policy.allowsFrame(focus: incognito))
        #expect(!policy.allowsFrame(focus: ownByBundle))
    }
}

@Suite struct PrivateWindowSignalTests {
    private let policy = PrivacyPolicy()

    private func chrome(title: String = "Wikipedia", identifier: String? = nil, report: BrowserReport = .notAsked) -> PrivacyTarget {
        PrivacyTarget(appName: "Google Chrome", bundleID: "com.google.Chrome", pid: 30, windowTitle: title,
                      windowIdentifier: identifier, browserReport: report)
    }

    @Test(arguments: ["bigIncognitoBrowserWindow-1", "PrivateWindow", "INCOGNITO", "x-private-y"])
    func identifierMarksPrivate(identifier: String) {
        #expect(policy.verdict(for: chrome(identifier: identifier)) == .privateWindow)
    }

    @Test(arguments: ["bigBrowserWindow-1", "AXStandardWindow", "", "priv-ate"])
    func ordinaryIdentifiers(identifier: String) {
        #expect(policy.verdict(for: chrome(identifier: identifier)) == .allowed)
    }

    @Test func browserReports() {
        #expect(policy.verdict(for: chrome(report: .privateWindow)) == .privateWindow)
        #expect(policy.verdict(for: chrome(report: .pending)) == .privateWindow)
        #expect(policy.verdict(for: chrome(report: .normal)) == .allowed)
        #expect(policy.verdict(for: chrome(report: .notAsked)) == .allowed)
    }

    /// The browser saying "normal" doesn't override the title check (screenpipe runs both).
    @Test func titleStillCountsWhenBrowserSaysNormal() {
        #expect(policy.verdict(for: chrome(title: "Neuer Tab (Inkognito)", report: .normal)) == .privateWindow)
    }

    /// Pending blocks clicks and frames only; typing goes on (screenpipe parity).
    @Test func pendingBlocksClicksAndFramesOnly() {
        let pending = chrome(report: .pending)
        #expect(policy.decision(for: .click, focus: pending, clickTarget: pending) == .drop)
        #expect(!policy.allowsFrame(focus: pending))
        #expect(policy.decision(for: .text, focus: pending) == .record)
    }

    @Test func excludedExtensionPage() {
        let popup = PrivacyTarget(appName: "Google Chrome", windowTitle: "New Login", extensionPageText: ["New Login", "Bitwarden"])
        #expect(policy.verdict(for: popup) == .excludedApp)
        #expect(policy.decision(for: .text, focus: popup) == .drop)
        #expect(policy.decision(for: .appSwitch, focus: popup) == .appNameOnly)
        let other = PrivacyTarget(appName: "Google Chrome", windowTitle: "Dark Reader", extensionPageText: ["Dark Reader", "Settings"])
        #expect(policy.verdict(for: other) == .allowed)
    }

    /// Only extension pages are checked: a normal page mentioning 1Password is just a title.
    @Test func normalPageMentioningAPasswordManager() {
        #expect(policy.verdict(for: chrome(title: "1Password review - The Verge")) == .allowed)
    }

    @Test(arguments: [
        ("chrome-extension://nngceckbapebfimnlniiiahkandclblb/popup/index.html", true),
        ("moz-extension://1234/popup.html", true),
        ("safari-web-extension://ABCD/popup.html", true),
        ("extension://abc/popup.html", true),
        ("CHROME-EXTENSION://abc", true),
        ("https://bitwarden.com", false),
        ("chrome://settings", false),
        ("not a url", false),
    ])
    func extensionURLs(url: String, expected: Bool) {
        #expect(PrivacyPolicy.isBrowserExtensionURL(url) == expected)
    }

    @Test func nilURLIsNotAnExtension() {
        #expect(!PrivacyPolicy.isBrowserExtensionURL(nil))
    }
}

@Suite struct ClipboardContentTests {
    private let policy = PrivacyPolicy()
    private let safari = PrivacyTarget(appName: "Safari", windowTitle: "Sign in")

    @Test(arguments: [
        (["public.utf8-plain-text"], true),
        (["public.utf8-plain-text", "org.nspasteboard.ConcealedType"], false),
        (["org.nspasteboard.TransientType", "public.utf8-plain-text"], false),
        (["org.nspasteboard.AutoGeneratedType", "public.utf8-plain-text"], true),
        ([], true),
    ])
    func pasteboardMarkers(types: [String], allowed: Bool) {
        #expect(policy.clipboardContentAllowed(focus: safari, pasteboardTypes: types) == allowed)
    }

    @Test func pasteIntoPasswordFieldDropsContent() {
        var focus = safari
        focus.passwordFieldFocused = true
        #expect(!policy.clipboardContentAllowed(focus: focus, pasteboardTypes: ["public.utf8-plain-text"]))
        #expect(policy.decision(for: .clipboard, focus: focus) == .record)
    }
}
