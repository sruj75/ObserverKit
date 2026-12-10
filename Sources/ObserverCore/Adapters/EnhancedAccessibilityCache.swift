/// When to turn on a focused app's full Accessibility tree: a port of screenpipe's
/// `EnhancedModeCache::should_enable_once` (`tree/enhanced_mode_cache.rs`).
///
/// Chromium and Electron build their DOM accessibility tree only when asked. Each request makes the
/// renderer rebuild it, which can commit a pending composition into the focused field ("phantom
/// text"), so a pid is asked once and again only after it has been unseen for 5 minutes. Every
/// call refreshes the pid's timestamp, so a pid that stays focused is never asked twice.
public struct EnhancedAccessibilityCache: Sendable {
    /// Screenpipe's `DEFAULT_TTL` (60 s) × `EVICT_AFTER_TTLS` (5).
    public static let evictAfter: Duration = .seconds(300)

    private var lastSeen: [Int32: ContinuousClock.Instant] = [:]

    public init() {}

    /// True only the first time `pid` is seen, or after it went unseen for `evictAfter`.
    public mutating func shouldEnable(pid: Int32, now: ContinuousClock.Instant) -> Bool {
        lastSeen = lastSeen.filter { now - $0.value < Self.evictAfter }
        let first = lastSeen[pid] == nil
        lastSeen[pid] = now
        return first
    }
}
