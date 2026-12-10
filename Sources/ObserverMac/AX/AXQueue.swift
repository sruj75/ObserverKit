import Dispatch
import os

/// A serial queue for Accessibility queries.
///
/// `shared` is the equivalent of screenpipe's `AX_QUERY_LOCK`, which serializes click attribution
/// and the focused-element read (concurrent queries there corrupted AppKit's accessibility caches).
/// Clicks wait their turn with `run`. The focused-element read uses `tryRun`, which skips instead
/// of queueing when a click is running or waiting, as screenpipe's `try_lock` there does.
///
/// `walk` runs window walks one at a time. Screenpipe's tree walker runs on its own thread and
/// never takes `AX_QUERY_LOCK`, so a 250 ms walk can't age a click past its 2 s limit.
final class AXQueue: Sendable {
    static let shared = AXQueue(label: "com.neuroprod.observer.ax")
    static let walk = AXQueue(label: "com.neuroprod.observer.ax-walk")

    private let queue: DispatchQueue
    /// Queries queued or running.
    private let pending = OSAllocatedUnfairLock(initialState: 0)

    init(label: String) {
        queue = DispatchQueue(label: label, qos: .userInitiated)
    }

    /// Runs `work` on the AX queue after any queries ahead of it.
    func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        pending.withLock { $0 += 1 }
        return await dispatch(work)
    }

    /// Runs `work` only if no other query is queued or running; otherwise returns nil at once.
    func tryRun<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T? {
        let claimed = pending.withLock { count -> Bool in
            guard count == 0 else { return false }
            count += 1
            return true
        }
        guard claimed else { return nil }
        return await dispatch(work)
    }

    /// Runs `work` on the queue; the caller has already counted it in `pending`.
    private func dispatch<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async {
                _ = AXElement.ensureGlobalTimeout
                let result = work()
                self.pending.withLock { $0 -= 1 }
                continuation.resume(returning: result)
            }
        }
    }
}
