import Testing
@testable import ObserverCore

/// Screenpipe's `excluded_sck_window_ids_from_cg_windows`.
@Suite struct ExcludedScreenWindowTests {
    private func window(_ id: UInt32, _ owner: String = "Google Chrome", pid: Int32 = 10, title: String, layer: Int = 0) -> ScreenWindow {
        ScreenWindow(id: id, ownerName: owner, pid: pid, title: title, layer: layer)
    }

    private func excluded(_ windows: [ScreenWindow], apps: Set<Int32> = [], browser: (ScreenWindow) -> Bool = { _ in false }) -> Set<UInt32> {
        PrivacyPolicy.excludedScreenWindows(windows, excludedAppPIDs: apps, browserSaysPrivate: browser)
    }

    /// Every window of an excluded app, popups and menus included; other apps' windows stay.
    @Test func excludedAppsLoseAllTheirWindows() {
        let windows = [
            window(1, "Keychain Access", pid: 30, title: "Keychain Access"),
            window(2, "Keychain Access", pid: 30, title: "", layer: 101),
            window(3, "Notes", pid: 20, title: "Notes"),
        ]
        #expect(excluded(windows, apps: [30]) == [1, 2])
    }

    /// Only the private window: the browser's other windows are still drawn.
    @Test func titleMarkerMakesAWindowPrivate() {
        let windows = [window(1, "Firefox", title: "Docs — Mozilla Firefox Private Browsing"), window(2, "Firefox", title: "Docs")]
        #expect(excluded(windows) == [1])
    }

    /// Chrome's window-server title is the bare tab title, with no "(Incognito)" marker. The
    /// browser's answer lists incognito windows by that same tab title.
    @Test func browserAnswerMakesAWindowPrivate() {
        let windows = [window(1, title: "Privacy - Wikipedia"), window(2, title: "Observation - Wikipedia")]
        #expect(excluded(windows) { $0.title == "Privacy - Wikipedia" } == [1])
    }

    /// Screenpipe asks only about layer-0 windows: menu bar extras and overlays never host browsing.
    @Test func onlyNormalWindowsCanBePrivate() {
        let windows = [window(1, title: "Private Browsing", layer: 25), window(2, title: "x", layer: 3)]
        var asked: [UInt32] = []
        #expect(excluded(windows) { asked.append($0.id); return true }.isEmpty)
        #expect(asked.isEmpty)
    }

    @Test func windowsWithoutIDOrOwnerAreSkipped() {
        let windows = [window(0, pid: 30, title: "Incognito"), window(3, "", pid: 30, title: "Incognito")]
        #expect(excluded(windows, apps: [30]) { _ in true }.isEmpty)
    }

    /// The browser is asked only when the excluded app list or the title doesn't already decide.
    @Test func browserIsAskedOnlyWhenNeeded() {
        var asked: [UInt32] = []
        let windows = [window(1, title: "New Tab - Google Chrome (Incognito)"), window(2, title: "Docs"), window(4, "Keychain Access", pid: 30, title: "Keychain Access")]
        #expect(excluded(windows, apps: [30]) { asked.append($0.id); return false } == [1, 4])
        #expect(asked == [2])
    }
}

/// Screenpipe's `capture_exclusions.rs` tier tests.
@Suite struct ScreenExclusionCacheTests {
    private let start = ContinuousClock.now
    private let known: Set<UInt32> = [1, 2]

    /// `storage_exclusion_cache_cold_or_stale_fails_closed`, cold half.
    /// A preview with a cold cache leaves nothing out (`probe_excluded_sck_window_ids`).
    @Test func coldCacheBacksNoStoredFrame() {
        let cache = ScreenExclusionCache()
        #expect(cache.fallback(forStorage: true, now: start) == nil)
        #expect(cache.fallback(forStorage: false, now: start) == [])
    }

    /// `storage_cache_freshness_is_inclusive_at_the_boundary`.
    @Test func storedFrameUsesAnExclusionUpTo60SecondsOld() {
        var cache = ScreenExclusionCache()
        cache.store(known, now: start)
        #expect(cache.fallback(forStorage: true, now: start + .seconds(60)) == known)
        #expect(cache.fallback(forStorage: true, now: start + .seconds(61)) == nil)
    }

    /// The probe tier takes the last exclusion of any age.
    @Test func previewUsesAnExclusionOfAnyAge() {
        var cache = ScreenExclusionCache()
        cache.store(known, now: start)
        #expect(cache.fallback(forStorage: false, now: start + .seconds(3600)) == known)
    }

    @Test func aLaterRefreshReplacesTheEarlierOne() {
        var cache = ScreenExclusionCache()
        cache.store([1], now: start)
        cache.store(known, now: start + .seconds(50))
        #expect(cache.fallback(forStorage: true, now: start + .seconds(100)) == known)
    }
}
