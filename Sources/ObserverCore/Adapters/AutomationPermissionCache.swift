/// Remembers Automation (Apple Events) permission answers per app. A grant is kept for the
/// session; a denial or unasked state is checked again after 30 s, so a grant given in System
/// Settings is picked up. A denial recorded after a grant (a status check saw a revoke) replaces it.
package struct AutomationPermissionCache: Sendable {
    package static let recheckInterval: Duration = .seconds(30)

    private var granted: Set<String> = []
    private var deniedAt: [String: ContinuousClock.Instant] = [:]

    package init() {}

    /// The cached answer for `bundleID`, or nil when it must be checked now.
    package func cached(_ bundleID: String, now: ContinuousClock.Instant) -> Bool? {
        if granted.contains(bundleID) { return true }
        if let deniedAt = deniedAt[bundleID], now - deniedAt < Self.recheckInterval { return false }
        return nil
    }

    package mutating func record(_ bundleID: String, granted isGranted: Bool, now: ContinuousClock.Instant) {
        if isGranted {
            granted.insert(bundleID)
            deniedAt[bundleID] = nil
        } else {
            granted.remove(bundleID)
            deniedAt[bundleID] = now
        }
    }
}
