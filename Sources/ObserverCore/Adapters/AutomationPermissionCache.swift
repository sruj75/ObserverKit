/// Remembers Automation (Apple Events) permission answers per app, as screenpipe's
/// `arc_automation_granted` does: a grant is kept for the session; a denial or unasked state is
/// checked again after 30 s, so a grant given in System Settings is picked up. A denial recorded
/// after a grant (the menu saw a revoke) replaces it.
public struct AutomationPermissionCache: Sendable {
    public static let recheckInterval: Duration = .seconds(30)

    private var granted: Set<String> = []
    private var deniedAt: [String: ContinuousClock.Instant] = [:]

    public init() {}

    /// The cached answer for `bundleID`, or nil when it must be checked now.
    public func cached(_ bundleID: String, now: ContinuousClock.Instant) -> Bool? {
        if granted.contains(bundleID) { return true }
        if let deniedAt = deniedAt[bundleID], now - deniedAt < Self.recheckInterval { return false }
        return nil
    }

    public mutating func record(_ bundleID: String, granted isGranted: Bool, now: ContinuousClock.Instant) {
        if isGranted {
            granted.insert(bundleID)
            deniedAt[bundleID] = nil
        } else {
            granted.remove(bundleID)
            deniedAt[bundleID] = now
        }
    }
}
