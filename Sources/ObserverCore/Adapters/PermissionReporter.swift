/// Which permission changes to report. `SystemState` reads the system and asks this what to publish.
///
/// - For 10 s after unlock, wake or a display change (`startGrace`), changes are not reported.
///   Preflight checks briefly read "denied" while TCC catches up and the capture stream is
///   rebuilt, which was the main cause of false permission-loss reports. A real change is
///   reported by the first update after the grace.
/// - A permission lost within 5 s of its previous loss is not reported again, so toggling it in
///   System Settings doesn't flap; a restore is always reported.
package struct PermissionReporter: Sendable {
    package static let grace: Duration = .seconds(10)
    package static let lossCooldown: Duration = .seconds(5)

    /// The status last reported (or the initial one).
    package private(set) var reported: PermissionStatus
    private var graceUntil: ContinuousClock.Instant?
    private var lastLoss: [Permission: ContinuousClock.Instant] = [:]

    package init(initial: PermissionStatus) {
        reported = initial
    }

    /// Unlock, wake or a display change.
    package mutating func startGrace(now: ContinuousClock.Instant) {
        graceUntil = now + Self.grace
    }

    /// The status to publish for what the system reports now, or nil when nothing is reported.
    package mutating func update(_ current: PermissionStatus, now: ContinuousClock.Instant) -> PermissionStatus? {
        if let graceUntil, now < graceUntil { return nil }
        var next = reported
        for permission in Permission.allCases where current[permission] != reported[permission] {
            let lost = !current[permission]
            if lost, let previous = lastLoss[permission], now - previous < Self.lossCooldown {
                continue
            }
            next[permission] = current[permission]
            if lost { lastLoss[permission] = now }
        }
        guard next != reported else { return nil }
        reported = next
        return next
    }
}
