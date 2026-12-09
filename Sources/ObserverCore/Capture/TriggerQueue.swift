/// The capture loop's trigger buffer: screenpipe's broadcast channel (`TRIGGER_CHANNEL_BUFFER`).
///
/// Producers push without waiting, and the loop drains everything on each tick instead of awaiting
/// the next trigger: screenpipe found the awaiting task sometimes never resumed in production and
/// switched to sleep-then-drain. When full, the oldest request is dropped, as a lagging broadcast
/// receiver skips the oldest messages; events of dropped requests stay unlinked to a frame.
/// (Screenpipe forces a `manual` capture when a lagged drain leaves nothing after its per-monitor and
/// settings filters. We don't filter drained requests, so a full buffer always yields a request.)
public struct TriggerQueue: Sendable {
    /// Screenpipe's `TRIGGER_CHANNEL_BUFFER`, sized for a typing burst during a slow capture.
    public static let capacity = 4096

    private var pending: [TriggerRequest] = []

    public init() {}

    public var isEmpty: Bool { pending.isEmpty }

    public mutating func push(_ request: TriggerRequest) {
        if pending.count == Self.capacity {
            pending.removeFirst()
        }
        pending.append(request)
    }

    /// Everything buffered, merged as `TriggerRequest.merge` (screenpipe's `reduce_drained_triggers`).
    /// Nil when empty.
    public mutating func drain() -> TriggerRequest? {
        defer { pending.removeAll(keepingCapacity: true) }
        return TriggerRequest.merge(pending)
    }
}
