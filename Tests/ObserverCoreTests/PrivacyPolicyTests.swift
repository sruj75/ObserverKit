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

    @Test(arguments: [EventType.text, .key, .move, .scroll, .clipboard, .windowFocus])
    func focusGatedTypes(type: EventType) {
        #expect(policy.decision(for: type, focus: normal) == .record)
        #expect(policy.decision(for: type, focus: excluded) == .drop)
        #expect(policy.decision(for: type, focus: incognito) == .drop)
        #expect(policy.decision(for: type, focus: ownByBundle) == .drop)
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
