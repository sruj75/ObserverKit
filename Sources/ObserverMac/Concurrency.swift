import Foundation
import os

extension DispatchQueue {
    /// Runs blocking `work` on this queue and returns its result to the awaiting task.
    public func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            async { continuation.resume(returning: work()) }
        }
    }
}

/// Runs `work`, giving up after `limit`: nil on timeout; `work`'s error is rethrown.
///
/// The work is abandoned, not cancelled: ScreenCaptureKit and AX calls ignore cancellation and
/// sometimes never complete (after wake or a display change), as screenpipe's `tokio::timeout`
/// around blocking calls. A result that arrives late goes to `onLate`; callers make sure it has no
/// other effect.
public func withDeadline<T: Sendable>(
    _ limit: Duration,
    onLate: @escaping @Sendable (T) -> Void = { _ in },
    _ work: @escaping @Sendable () async throws -> T
) async throws -> T? {
    let finished = OSAllocatedUnfairLock(initialState: false)
    let claim: @Sendable () -> Bool = { finished.withLock { done in defer { done = true }; return !done } }
    return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T?, any Error>) in
        let timer = Task {
            try? await Task.sleep(for: limit)
            if claim() { continuation.resume(returning: nil) }
        }
        Task {
            do {
                let value = try await work()
                if claim() {
                    timer.cancel()
                    continuation.resume(returning: value)
                } else {
                    onLate(value)
                }
            } catch {
                if claim() {
                    timer.cancel()
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
