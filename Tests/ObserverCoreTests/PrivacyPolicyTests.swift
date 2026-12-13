import Foundation
import Testing
@testable import ObserverCore

@Suite struct ExcludedAppTests {
    private let policy = PrivacyPolicy()

    @Test(arguments: PrivacyPolicy.defaultExcludedApps)
    func defaultListMatches(app: String) {
        #expect(!policy.shouldCaptureApp(app))
        #expect(!policy.shouldCaptureApp(app.uppercased()))
    }

    /// Substring matches, such as "1password 7".
    @Test(arguments: ["1Password 8", "1password 7", "bitwarden", "KeePassXC Beta"])
    func matchesCaseInsensitiveSubstring(app: String) {
        #expect(!policy.shouldCaptureApp(app))
    }

    /// Apple's Passwords app is not on the default list.
    @Test(arguments: ["Passwordless Demo", "Pass", "Notes", "Keychain", "Safari", "Dash", "Passwords"])
    func lookalikesAreCaptured(app: String) {
        #expect(policy.shouldCaptureApp(app))
    }

    /// An unknown app is not captured.
    @Test(arguments: [nil, "", "   "] as [String?])
    func unknownAppIsNotCaptured(app: String?) {
        #expect(!policy.shouldCaptureApp(app))
    }

    @Test func customListReplacesDefaults() {
        let custom = PrivacyPolicy(excludedApps: ["Signal"])
        #expect(!custom.shouldCaptureApp("signal"))
        #expect(custom.shouldCaptureApp("1Password"))
    }

    /// An empty substring would match every app; blank entries from `defaults write` are ignored.
    @Test func blankEntriesExcludeNothing() {
        let custom = PrivacyPolicy(excludedApps: ["", "  ", " Signal "])
        #expect(custom.shouldCaptureApp("Notes"))
        #expect(!custom.shouldCaptureApp("Signal"))
    }
}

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
    @Test func commonCases() {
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

    /// "pin" is a plain substring, so this over-matches; it only loses data.
    @Test func pinSubstringOverMatches() {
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

@Suite struct FocusEventTests {
    private let policy = PrivacyPolicy()

    @Test func excludedAppBlocks() {
        #expect(!policy.allowsFocusEvents(PrivacyTarget(appName: "1Password", windowTitle: "Vault")))
    }

    /// The focus gate does not check private windows: input there is recorded.
    @Test func privateWindowIsAllowed() {
        #expect(policy.allowsFocusEvents(PrivacyTarget(appName: "Google Chrome", windowTitle: "New Tab - Google Chrome (Incognito)")))
        #expect(policy.allowsFocusEvents(PrivacyTarget(appName: "Arc", windowTitle: "Docs", windowIdentifier: "bigIncognitoBrowserWindow-1")))
    }

    @Test func unknownAppBlocks() {
        #expect(!policy.allowsFocusEvents(PrivacyTarget(windowTitle: "Untitled")))
    }

    @Test func normalAppIsAllowed() {
        #expect(policy.allowsFocusEvents(PrivacyTarget(appName: "Safari", windowTitle: "Apple")))
    }
}

@Suite struct ClickTests {
    private let policy = PrivacyPolicy(ownPID: 4242)

    @Test func normalWindowIsAllowed() {
        #expect(policy.allowsClick(PrivacyTarget(appName: "Safari", pid: 10, windowTitle: "Apple")))
    }

    @Test func ownProcessIsDropped() {
        #expect(!policy.allowsClick(PrivacyTarget(appName: "Neuroprod Observer", pid: 4242, windowTitle: "Menu")))
    }

    @Test func excludedAppIsDropped() {
        #expect(!policy.allowsClick(PrivacyTarget(appName: "Bitwarden", pid: 11, windowTitle: "Vault")))
    }

    @Test(arguments: [nil, "", "   ", "\n"] as [String?])
    func missingWindowTitleIsDropped(title: String?) {
        #expect(!policy.allowsClick(PrivacyTarget(appName: "Safari", pid: 10, windowTitle: title)))
    }

    @Test func privateTitleIsDropped() {
        #expect(!policy.allowsClick(PrivacyTarget(appName: "Google Chrome", pid: 12, windowTitle: "New Tab - Google Chrome (Incognito)")))
    }

    /// Clicks check the title only.
    @Test func identifierAndBrowserAnswerAreNotChecked() {
        #expect(policy.allowsClick(PrivacyTarget(appName: "Dia", pid: 13, windowTitle: "Docs", windowIdentifier: "bigIncognitoBrowserWindow-1")))
        #expect(policy.allowsClick(PrivacyTarget(appName: "Google Chrome", pid: 12, windowTitle: "Docs", browserSaysPrivate: true)))
    }
}

@Suite struct FrameTests {
    private let policy = PrivacyPolicy()

    @Test func normalWindowIsAllowed() {
        #expect(policy.allowsFrame(PrivacyTarget(appName: "Safari", windowTitle: "Apple", windowIdentifier: "AXStandardWindow")))
    }

    @Test func excludedAppBlocks() {
        #expect(!policy.allowsFrame(PrivacyTarget(appName: "1Password", windowTitle: "Vault")))
    }

    @Test(arguments: ["bigIncognitoBrowserWindow-1", "PrivateWindow", "INCOGNITO", "x-private-y"])
    func privateIdentifierBlocks(identifier: String) {
        #expect(!policy.allowsFrame(PrivacyTarget(appName: "Arc", windowTitle: "Docs", windowIdentifier: identifier)))
    }

    @Test(arguments: [nil, "bigBrowserWindow-1", "AXStandardWindow", "", "priv-ate"] as [String?])
    func otherIdentifiersAreNotPrivate(identifier: String?) {
        #expect(!PrivacyPolicy.isPrivateWindowIdentifier(identifier))
    }

    @Test func browserAnswerBlocks() {
        #expect(!policy.allowsFrame(PrivacyTarget(appName: "Google Chrome", windowTitle: "Docs", browserSaysPrivate: true)))
    }

    @Test func privateTitleBlocks() {
        #expect(!policy.allowsFrame(PrivacyTarget(appName: "Firefox", windowTitle: "Mozilla Firefox (Private Browsing)")))
    }
}

/// The host app that links ObserverKit is never captured into frames, and never recorded as a
/// click target, but time spent in it is still visible through its focus and input events.
@Suite struct HostAppTests {
    private let policy = PrivacyPolicy(ownPID: 4242)
    private let host = PrivacyTarget(appName: "Host", pid: 4242, windowTitle: "Onboarding")

    @Test func noFrameWhileTheHostIsFocused() {
        #expect(!policy.allowsFrame(host))
    }

    @Test func otherProcessesStillGetFrames() {
        #expect(policy.allowsFrame(PrivacyTarget(appName: "Host", pid: 10, windowTitle: "Onboarding")))
    }

    @Test func hostFocusEventsAreStillRecorded() {
        #expect(policy.allowsFocusEvents(host))
    }

    @Test func clicksOnTheHostAreDropped() {
        #expect(!policy.allowsClick(host))
    }

    @Test func thisProcessIsTheDefaultHost() {
        let pid = ProcessInfo.processInfo.processIdentifier
        #expect(!PrivacyPolicy().allowsFrame(PrivacyTarget(appName: "Host", pid: pid, windowTitle: "Onboarding")))
    }
}
