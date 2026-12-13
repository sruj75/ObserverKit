/// When to turn on a focused app's full Accessibility tree.
///
/// Chromium and Electron build their DOM accessibility tree only when asked. Each request makes the
/// renderer rebuild it, which can commit a pending composition into the focused field ("phantom
/// text"), so a pid is asked once and again only after it has been unseen for 5 minutes. Every
/// call refreshes the pid's timestamp, so a pid that stays focused is never asked twice.
package struct EnhancedAccessibilityCache: Sendable {
    package static let evictAfter: Duration = .seconds(300)

    private var lastSeen: [Int32: ContinuousClock.Instant] = [:]

    package init() {}

    /// True only the first time `pid` is seen, or after it went unseen for `evictAfter`.
    package mutating func shouldEnable(pid: Int32, now: ContinuousClock.Instant) -> Bool {
        lastSeen = lastSeen.filter { now - $0.value < Self.evictAfter }
        let first = lastSeen[pid] == nil
        lastSeen[pid] = now
        return first
    }
}
