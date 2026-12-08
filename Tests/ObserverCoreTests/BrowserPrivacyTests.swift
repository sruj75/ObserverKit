import Foundation
import Testing
@testable import ObserverCore

@Suite struct BrowserAutomationTargetTests {
    @Test(arguments: [
        ("com.google.Chrome", "Google Chrome"),
        ("com.google.chrome", "Google Chrome"),
        ("com.brave.Browser", "Brave Browser"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
        ("com.operasoftware.Opera", "Opera"),
        ("org.chromium.Chromium", "Chromium"),
    ])
    func catalog(bundleID: String, name: String) {
        #expect(BrowserAutomationTarget.target(forBundleID: bundleID)?.appleScriptName == name)
    }

    /// No incognito property in their scripting dictionaries; identifier and title checks only.
    @Test(arguments: ["company.thebrowser.dia", "company.thebrowser.Browser", "com.apple.Safari", "org.mozilla.firefox"])
    func notQueryable(bundleID: String) {
        #expect(BrowserAutomationTarget.target(forBundleID: bundleID) == nil)
    }

    @Test func nilBundleID() {
        #expect(BrowserAutomationTarget.target(forBundleID: nil) == nil)
    }

    @Test func scriptAsksTheNamedAppWithATimeout() {
        let script = BrowserAutomationTarget.target(forBundleID: "com.google.Chrome")!.script
        #expect(script.contains(#"tell application "Google Chrome""#))
        #expect(script.contains("with timeout of 1 second"))
        #expect(script.contains(#"mode of w is "incognito""#))
        #expect(script.contains("incognito of w"))
        #expect(script.contains("not_running"))
    }
}

@Suite struct BrowserReportParserTests {
    private let rs = "\u{1E}"
    private let us = "\u{1F}"

    @Test func noWindows() {
        #expect(BrowserAutomationTarget.parse("ok\(rs)\n") == [:])
    }

    @Test func severalWindows() {
        let output = "ok\(rs)0\(us)GitHub\(rs)1\(us)Secret Page\(rs)0\(us)\(rs)\n"
        #expect(BrowserAutomationTarget.parse(output) == ["GitHub": false, "Secret Page": true, "": false])
    }

    /// Titles keep their own separators and spaces; only the record and unit separators split.
    @Test func titlesWithPunctuation() {
        let output = "ok\(rs)1\(us)a - b — c ~~~ d\(rs)"
        #expect(BrowserAutomationTarget.parse(output) == ["a - b — c ~~~ d": true])
    }

    @Test func sharedTitleIsPrivateIfAnyWindowIs() {
        let output = "ok\(rs)0\(us)New Tab\(rs)1\(us)New Tab\(rs)0\(us)New Tab\(rs)"
        #expect(BrowserAutomationTarget.parse(output) == ["New Tab": true])
    }

    @Test(arguments: ["not_running", "", "garbage", "ok", "ok\u{1E}2\u{1F}x\u{1E}", "ok\u{1E}nounit\u{1E}"])
    func malformedIsNil(output: String) {
        #expect(BrowserAutomationTarget.parse(output) == nil)
    }
}

@Suite struct BrowserWindowModeCacheTests {
    private let chrome = "com.google.Chrome"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: Double) -> Date { t0.addingTimeInterval(seconds) }

    private func report(
        _ cache: inout BrowserWindowModeCache, _ title: String?, since: Double, now: Double
    ) -> (BrowserReport, Bool) {
        let result = cache.report(bundleID: chrome, title: title, since: at(since), now: at(now))
        return (result.report, result.startQuery)
    }

    @Test func noAnswerIsPendingAndAsksOnce() {
        var cache = BrowserWindowModeCache()
        #expect(report(&cache, "A", since: 0, now: 0) == (.pending, true))
        #expect(report(&cache, "A", since: 0, now: 0.1) == (.pending, false))
        #expect(report(&cache, "B", since: 0.1, now: 0.1) == (.pending, false))
    }

    @Test func answerFromAQueryStartedAfterSinceIsTrusted() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "A", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: ["A": false, "Secret": true], now: at(0.2))
        #expect(report(&cache, "A", since: 0, now: 0.3) == (.normal, false))
        #expect(report(&cache, "Secret", since: 0, now: 0.3) == (.privateWindow, false))
    }

    /// Titles aren't window identities: an answer from before the window got its title is not reused.
    @Test func answerOlderThanSinceIsNotReused() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "Google", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: ["Google": false], now: at(0.2))
        #expect(report(&cache, "Google", since: 3_600, now: 3_600) == (.pending, true))
        cache.record(bundleID: chrome, modes: ["Google": true], now: at(3_600.2))
        #expect(report(&cache, "Google", since: 3_600, now: 3_600.3) == (.privateWindow, false))
    }

    /// A query already running when the title changed can't vouch for it; a new one is requested.
    @Test func titleChangedDuringAQueryNeedsAnotherQuery() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "A", since: 0, now: 0)
        #expect(report(&cache, "New", since: 0.1, now: 0.1) == (.pending, false))
        cache.record(bundleID: chrome, modes: ["A": false], now: at(0.2))
        #expect(report(&cache, "New", since: 0.1, now: 0.3) == (.pending, true))
    }

    @Test func titleMissingFromATrustedAnswerIsNormal() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "AX Title", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: ["Script Title": false], now: at(0.2))
        #expect(report(&cache, "AX Title", since: 0, now: 0.3) == (.normal, false))
    }

    @Test(arguments: ["Secret", "Secret - Google Chrome", "Secret — Google Chrome", "Secret - Google Chrome - Work"])
    func axTitleMayAddABrowserSuffix(title: String) {
        #expect(BrowserWindowModeCache.mode(of: title, in: ["Secret": true]) == true)
    }

    @Test func modeMatching() {
        #expect(BrowserWindowModeCache.mode(of: "Secrets", in: ["Secret": true]) == nil)
        #expect(BrowserWindowModeCache.mode(of: "New Tab", in: ["New Tab": false]) == false)
        #expect(BrowserWindowModeCache.mode(of: "A - B", in: ["A": true, "A - B": false]) == true)
        #expect(BrowserWindowModeCache.mode(of: "x", in: [:]) == nil)
    }

    @Test func failureBacksOffThirtySeconds() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "A", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: nil, now: at(1))
        #expect(report(&cache, "A", since: 0, now: 2) == (.notAsked, false))
        #expect(report(&cache, "A", since: 0, now: 30.9) == (.notAsked, false))
        #expect(report(&cache, "A", since: 0, now: 31) == (.pending, true))
    }

    /// A failure must not reopen a window the browser already called private.
    @Test func knownPrivateStaysPrivateDuringBackoff() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "Secret", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: ["Secret": true], now: at(0.2))
        _ = report(&cache, "Secret", since: 10, now: 10)
        cache.record(bundleID: chrome, modes: nil, now: at(11))
        #expect(report(&cache, "Secret", since: 10, now: 12) == (.privateWindow, false))
        #expect(report(&cache, "Other", since: 12, now: 12) == (.notAsked, false))
    }

    /// A query that never reports back counts as failed, so pending can't stick.
    @Test func unansweredQueryTimesOut() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "A", since: 0, now: 0)
        #expect(report(&cache, "A", since: 0, now: 1.9) == (.pending, false))
        #expect(report(&cache, "A", since: 0, now: 2) == (.notAsked, false))
        // A late answer is ignored.
        cache.record(bundleID: chrome, modes: ["A": true], now: at(2.5))
        #expect(report(&cache, "A", since: 0, now: 3) == (.notAsked, false))
    }

    @Test func browsersAreIndependent() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, "A", since: 0, now: 0)
        cache.record(bundleID: chrome, modes: nil, now: at(0.1))
        let brave = cache.report(bundleID: "com.brave.Browser", title: "A", since: at(0.2), now: at(0.2))
        #expect(brave.report == .pending)
        #expect(brave.startQuery)
    }

    @Test func nilTitleIsTreatedAsEmpty() {
        var cache = BrowserWindowModeCache()
        _ = report(&cache, nil, since: 0, now: 0)
        cache.record(bundleID: chrome, modes: ["": true], now: at(0.1))
        #expect(report(&cache, nil, since: 0, now: 0.2) == (.privateWindow, false))
    }
}
