import Foundation
import Testing
@testable import ObserverCore

@Suite struct BrowserAutomationTargetTests {
    @Test(arguments: [
        ("Google Chrome", "Google Chrome"),
        ("google chrome", "Google Chrome"),
        ("Chrome", "Google Chrome"),
        ("Microsoft Edge", "Microsoft Edge"),
        ("Microsoft Edge Helper", "Microsoft Edge"),
        ("Brave Browser", "Brave Browser"),
        ("Vivaldi", "Vivaldi"),
        ("Opera", "Opera"),
        ("Chromium", "Chromium"),
    ])
    func aliases(appName: String, appleScriptName: String) {
        #expect(BrowserAutomationTarget.target(forAppName: appName)?.appleScriptName == appleScriptName)
    }

    /// Arc is in the catalog but can't be queried: its private windows are found by `AXIdentifier`.
    @Test func arcHasNoScript() {
        let arc = BrowserAutomationTarget.target(forAppName: "Arc")
        #expect(arc?.bundleID == "company.thebrowser.Browser")
        #expect(arc?.appleScriptName == nil)
        #expect(arc?.script == nil)
    }

    @Test(arguments: ["Dia", "Safari", "Firefox", "TextEdit", "Chromeless", "Operator"])
    func notInCatalog(appName: String) {
        #expect(BrowserAutomationTarget.target(forAppName: appName) == nil)
    }

    @Test func nilAppName() {
        #expect(BrowserAutomationTarget.target(forAppName: nil) == nil)
    }

    @Test func scriptAsksTheNamedApp() throws {
        let script = try #require(BrowserAutomationTarget.target(forAppName: "Chrome")?.script)
        #expect(script.contains(#"tell application "Google Chrome""#))
        #expect(script.contains(#"mode of w is "incognito""#))
        #expect(script.contains("incognito of w"))
        #expect(script.contains(#""~~~""#))
        #expect(script.contains(#"return "none""#))
        #expect(script.contains(#"return "not_running""#))
    }
}

@Suite struct BrowserCheckStateTests {
    @Test func fromRunningBrowsers() {
        let chrome = BrowserAutomationTarget.all.first { $0.bundleID == "com.google.Chrome" }!
        let brave = BrowserAutomationTarget.all.first { $0.bundleID == "com.brave.Browser" }!
        #expect(BrowserCheckState(browsers: []) == .noBrowserRunning)
        #expect(BrowserCheckState(browsers: [(chrome, true)]) == .allowed)
        #expect(BrowserCheckState(browsers: [(chrome, true), (brave, false)])
            == .needsPermission(bundleIDs: ["com.brave.Browser"]))
    }
}

@Suite struct BrowserScriptParserTests {
    @Test func notRunningIsAFailure() {
        #expect(BrowserAutomationTarget.parse("not_running\n") == nil)
    }

    @Test func noIncognitoWindows() {
        #expect(BrowserAutomationTarget.parse("none\n") == [])
    }

    @Test func severalIncognitoWindows() {
        #expect(BrowserAutomationTarget.parse("Secret Page~~~Dog\n") == ["Secret Page", "Dog"])
    }

    @Test func oneIncognitoWindow() {
        #expect(BrowserAutomationTarget.parse("Privacy - Wikipedia") == ["Privacy - Wikipedia"])
    }
}

@Suite struct BrowserIncognitoCacheTests {
    private let t0 = ContinuousClock.now
    private func at(_ seconds: Double) -> ContinuousClock.Instant { t0 + .milliseconds(Int(seconds * 1000)) }

    @Test func batchAnswerIsReusedWithinTTL() {
        var cache = BrowserIncognitoCache()
        var queries = 0
        let titles: Set<String> = ["Secret Page", "Dog"]
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Dog", now: at(0)) { _ in queries += 1; return titles } == true)
        #expect(cache.isIncognito(appName: "Google Chrome", title: "GitHub", now: at(1.9)) { _ in queries += 1; return [] } == false)
        #expect(queries == 1)
    }

    @Test func expiredAnswerRequeries() {
        var cache = BrowserIncognitoCache()
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Dog", now: at(0)) { _ in [] } == false)
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Dog", now: at(2)) { _ in ["Dog"] } == true)
    }

    @Test func failedQueryIsBackedOff() {
        var cache = BrowserIncognitoCache()
        var queries = 0
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Page", now: at(0)) { _ in queries += 1; return nil } == nil)
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Page", now: at(29.9)) { _ in queries += 1; return [] } == nil)
        #expect(queries == 1)
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Page", now: at(30)) { _ in queries += 1; return ["Page"] } == true)
        #expect(queries == 2)
    }

    /// AppleScript reports tab titles while the AX title adds " - Google Chrome (Incognito)"; the
    /// exact lookup misses it and the title check in `PrivacyPolicy.allowsFrame` catches it.
    @Test func matchIsExact() {
        var cache = BrowserIncognitoCache()
        let titles: Set<String> = ["Privacy - Wikipedia"]
        #expect(cache.isIncognito(appName: "Google Chrome", title: "Privacy - Wikipedia - Google Chrome (Incognito)", now: at(0)) { _ in titles } == false)
    }

    @Test func queryGetsTheAppleScriptName() {
        var cache = BrowserIncognitoCache()
        var asked: String?
        _ = cache.isIncognito(appName: "Microsoft Edge Helper", title: "x", now: at(0)) { asked = $0; return [] }
        #expect(asked == "Microsoft Edge")
    }

    @Test func browsersHaveSeparateEntries() {
        var cache = BrowserIncognitoCache()
        _ = cache.isIncognito(appName: "Google Chrome", title: "A", now: at(0)) { _ in ["A"] }
        #expect(cache.isIncognito(appName: "Brave Browser", title: "A", now: at(0.1)) { _ in [] } == false)
    }

    @Test(arguments: ["Arc", "Safari", "Dia"])
    func notQueryableNeverQueries(appName: String) {
        var cache = BrowserIncognitoCache()
        #expect(cache.isIncognito(appName: appName, title: "A", now: at(0)) { _ in
            Issue.record("must not query")
            return ["A"]
        } == nil)
    }
}
