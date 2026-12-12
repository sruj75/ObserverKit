import Testing
@testable import ObserverCore

@Suite struct PrivateScreenWindowTests {
    private func window(_ id: UInt32, _ owner: String = "Google Chrome", pid: Int32 = 10, title: String, layer: Int = 0) -> ScreenWindow {
        ScreenWindow(id: id, ownerName: owner, pid: pid, title: title, layer: layer)
    }

    @Test func titleMarkerMakesAWindowPrivate() {
        let windows = [window(1, "Firefox", title: "Docs — Mozilla Firefox Private Browsing"), window(2, "Firefox", title: "Docs")]
        #expect(PrivacyPolicy.privateScreenWindows(windows) { _ in false } == [1])
    }

    /// Chrome's window-server title is the bare tab title, with no "(Incognito)" marker. The
    /// browser's answer lists incognito windows by that same tab title.
    @Test func browserAnswerMakesAWindowPrivate() {
        let windows = [window(1, title: "Privacy - Wikipedia"), window(2, title: "Observation - Wikipedia")]
        #expect(PrivacyPolicy.privateScreenWindows(windows) { $0.title == "Privacy - Wikipedia" } == [1])
    }

    /// Screenpipe asks only about layer-0 windows: menu bar extras and overlays never host browsing.
    @Test func onlyNormalWindowsCount() {
        let windows = [window(1, title: "Private Browsing", layer: 25), window(2, title: "x", layer: 3)]
        var asked: [UInt32] = []
        #expect(PrivacyPolicy.privateScreenWindows(windows) { asked.append($0.id); return true }.isEmpty)
        #expect(asked.isEmpty)
    }

    @Test func windowsWithoutIDOrOwnerAreSkipped() {
        let windows = [window(0, title: "Incognito"), window(3, "", title: "Incognito")]
        #expect(PrivacyPolicy.privateScreenWindows(windows) { _ in true }.isEmpty)
    }

    @Test func browserIsNotAskedWhenTheTitleDecides() {
        var asked: [UInt32] = []
        let windows = [window(1, title: "New Tab - Google Chrome (Incognito)"), window(2, title: "Docs")]
        #expect(PrivacyPolicy.privateScreenWindows(windows) { asked.append($0.id); return false } == [1])
        #expect(asked == [2])
    }
}

@Suite struct ScreenExclusionTests {
    private let windows = [
        ScreenWindow(id: 1, ownerName: "Google Chrome", pid: 10, title: "Privacy - Wikipedia", layer: 0),
        ScreenWindow(id: 2, ownerName: "Google Chrome", pid: 10, title: "Observation - Wikipedia", layer: 0),
        ScreenWindow(id: 3, ownerName: "Google Chrome", pid: 10, title: "", layer: 20),
        ScreenWindow(id: 4, ownerName: "Notes", pid: 20, title: "Notes", layer: 0),
        ScreenWindow(id: 5, ownerName: "Keychain Access", pid: 30, title: "Keychain Access", layer: 0),
    ]

    @Test func withoutPrivateWindowsOnlyExcludedAppsAreLeftOut() {
        let exclusion = ScreenExclusion(windows: windows, excludedAppPIDs: [30, 99], privateWindows: [])
        #expect(exclusion == ScreenExclusion(excludedPIDs: [30, 99]))
    }

    /// The private window's app is excluded and its other normal windows are excepted back in, so a
    /// private window that opens later stays hidden; its popups stay hidden too.
    @Test func appWithAPrivateWindowKeepsItsOtherWindows() {
        let exclusion = ScreenExclusion(windows: windows, excludedAppPIDs: [30], privateWindows: [1])
        #expect(exclusion.excludedPIDs == [10, 30])
        #expect(exclusion.exceptedWindows == [2])
    }

    /// An excluded app stays excluded whole, even when one of its windows is also private.
    @Test func excludedAppIsNeverExceptedBackIn() {
        let exclusion = ScreenExclusion(windows: windows, excludedAppPIDs: [30], privateWindows: [5])
        #expect(exclusion == ScreenExclusion(excludedPIDs: [30]))
    }
}

@Suite struct ScreenExclusionRuleTests {
    /// An untitled normal window of the private window's app (a child window such as Chrome's
    /// link bubble) may belong to the private window, so it stays hidden.
    @Test func untitledWindowsAreNotExceptedBackIn() {
        let windows = [
            ScreenWindow(id: 1, ownerName: "Google Chrome", pid: 10, title: "Privacy - Wikipedia", layer: 0),
            ScreenWindow(id: 2, ownerName: "Google Chrome", pid: 10, title: "", layer: 0),
            ScreenWindow(id: 3, ownerName: "Google Chrome", pid: 10, title: "Docs", layer: 0),
        ]
        #expect(ScreenExclusion(windows: windows, excludedAppPIDs: [], privateWindows: [1]).exceptedWindows == [3])
    }
}

/// Screenpipe's `capture_exclusions.rs` tier tests.
@Suite struct ScreenExclusionCacheTests {
    private let start = ContinuousClock.now
    private let known = ScreenExclusion(excludedPIDs: [1, 10], exceptedWindows: [2])

    /// `storage_exclusion_cache_cold_or_stale_fails_closed`, cold half.
    @Test func coldCacheBacksNoStoredFrameAndNoPreview() {
        let cache = ScreenExclusionCache()
        #expect(cache.fallback(forStorage: true, now: start) == nil)
        #expect(cache.fallback(forStorage: false, now: start) == nil)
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
        cache.store(ScreenExclusion(excludedPIDs: [1]), now: start)
        cache.store(known, now: start + .seconds(50))
        #expect(cache.fallback(forStorage: true, now: start + .seconds(100)) == known)
    }
}
