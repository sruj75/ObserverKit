/// An on-screen window as the window server lists it (`CGWindowListCopyWindowInfo`), for
/// `PrivacyPolicy.excludedScreenWindows`.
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

/// The last windows worked out to leave out of screenshots, for when working them out again doesn't
/// finish in time: the access tiers of screenpipe's `capture_exclusions.rs`.
///
/// Listing windows and asking browsers can stall (an unresponsive window server or browser), so a
/// refresh is bounded by `refreshTimeout` and only one runs at a time. When it doesn't finish:
/// - a visual-check preview (nothing stored) uses the last answer of any age, or none;
/// - a stored frame uses the last answer only if it is at most `storageMaxStaleness` old;
///   otherwise the frame is stored without pixels (fail closed).
public struct ScreenExclusionCache: Sendable {
    /// Screenpipe's `EXCLUSION_REFRESH_TIMEOUT`.
    public static let refreshTimeout: Duration = .seconds(5)
    /// Screenpipe's `EXCLUSION_STORAGE_MAX_STALENESS`.
    public static let storageMaxStaleness: Duration = .seconds(60)

    private var last: Set<UInt32>?
    private var refreshedAt: ContinuousClock.Instant?

    public init() {}

    /// A refresh finished, even one whose caller stopped waiting.
    public mutating func store(_ windows: Set<UInt32>, now: ContinuousClock.Instant) {
        last = windows
        refreshedAt = now
    }

    /// The windows to leave out when this capture's refresh didn't finish: nil for a stored frame
    /// means its pixels must not be kept. A cold cache never backs a stored frame
    /// (`cache_ids_if_fresh`); a preview then leaves nothing out, as screenpipe's probe tier.
    public func fallback(forStorage: Bool, now: ContinuousClock.Instant) -> Set<UInt32>? {
        guard forStorage else { return last ?? [] }
        guard let refreshedAt, now - refreshedAt <= Self.storageMaxStaleness else { return nil }
        return last
    }
}
