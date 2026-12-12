/// The capture loop's trigger buffer.
///
/// Producers push without waiting, and the loop sleeps then drains everything on each tick, so it
/// never depends on a wakeup arriving. When full, the oldest request is dropped; its events stay
/// unlinked to a frame.
public struct TriggerQueue: Sendable {
    /// Sized for a typing burst during a slow capture.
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

    /// Everything buffered, merged by `TriggerRequest.merge`. Nil when empty.
    public mutating func drain() -> TriggerRequest? {
        defer { pending.removeAll(keepingCapacity: true) }
        return TriggerRequest.merge(pending)
    }
}
