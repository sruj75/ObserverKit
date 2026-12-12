/// An on-screen window as the window server lists it (`CGWindowListCopyWindowInfo`), for
/// `PrivacyPolicy.privateScreenWindows`.
public struct ScreenWindow: Sendable, Equatable {
    /// `kCGWindowNumber`, the same id as `SCWindow.windowID`.
    public var id: UInt32
    public var ownerName: String
    public var pid: Int32
    /// `kCGWindowName`: for Chrome the tab title, without the "(Incognito)" suffix of `AXTitle`.
    public var title: String
    /// `kCGWindowLayer`: 0 for normal app windows.
    public var layer: Int

    public init(id: UInt32, ownerName: String, pid: Int32, title: String, layer: Int) {
        self.id = id
        self.ownerName = ownerName
        self.pid = pid
        self.title = title
        self.layer = layer
    }
}

/// What a screenshot's content filter leaves out: whole apps (the observer, excluded apps, and
/// every app showing a private window), minus the windows of those apps that may still be drawn.
///
/// ScreenCaptureKit can't exclude apps and single windows in one filter, so an app with a private
/// window is excluded and its other titled normal (layer 0) windows are excepted back in. This fails
/// closed: a private window that opens after the filter was built belongs to an excluded app and
/// stays hidden, while that app's new windows, popups and tooltips are missing until the filter is
/// rebuilt. Short-lived popups are never excepted, so they don't force a rebuild.
public struct ScreenExclusion: Sendable, Equatable {
    public var excludedPIDs: Set<Int32>
    public var exceptedWindows: Set<UInt32>

    public init(excludedPIDs: Set<Int32>, exceptedWindows: Set<UInt32> = []) {
        self.excludedPIDs = excludedPIDs
        self.exceptedWindows = exceptedWindows
    }

    /// `excludedAppPIDs` (the observer and the excluded apps) are left out whole; the apps owning
    /// `privateWindows` are left out except for their other titled layer-0 `windows`.
    public init(windows: [ScreenWindow], excludedAppPIDs: Set<Int32>, privateWindows: Set<UInt32>) {
        let privateOwners = Set(windows.filter { privateWindows.contains($0.id) }.map(\.pid))
            .subtracting(excludedAppPIDs)
        self.init(
            excludedPIDs: excludedAppPIDs.union(privateOwners),
            exceptedWindows: Set(windows
                .filter { privateOwners.contains($0.pid) && $0.layer == 0 && !$0.title.isEmpty && !privateWindows.contains($0.id) }
                .map(\.id)))
    }
}

/// The last exclusion that was worked out, for when working it out again doesn't finish in time:
/// the access tiers of screenpipe's `capture_exclusions.rs`.
///
/// Listing windows and asking browsers can stall (an unresponsive window server or browser), so a
/// refresh is bounded by `refreshTimeout` and only one runs at a time. When it doesn't finish:
/// - a visual-check preview (nothing stored) uses the last exclusion of any age, or none;
/// - a stored frame uses the last exclusion only if it is at most `storageMaxStaleness` old;
///   otherwise the frame is stored without pixels (fail closed).
public struct ScreenExclusionCache: Sendable {
    /// Screenpipe's `EXCLUSION_REFRESH_TIMEOUT`.
    public static let refreshTimeout: Duration = .seconds(5)
    /// Screenpipe's `EXCLUSION_STORAGE_MAX_STALENESS`.
    public static let storageMaxStaleness: Duration = .seconds(60)

    private var last: ScreenExclusion?
    private var refreshedAt: ContinuousClock.Instant?

    public init() {}

    /// A refresh finished, even one whose caller stopped waiting.
    public mutating func store(_ exclusion: ScreenExclusion, now: ContinuousClock.Instant) {
        last = exclusion
        refreshedAt = now
    }

    /// The exclusion to use when this capture's refresh didn't finish: nil for a stored frame means
    /// its pixels must not be kept. A cold cache never backs a stored frame (`cache_ids_if_fresh`).
    public func fallback(forStorage: Bool, now: ContinuousClock.Instant) -> ScreenExclusion? {
        guard forStorage else { return last }
        guard let refreshedAt, now - refreshedAt <= Self.storageMaxStaleness else { return nil }
        return last
    }
}
