import Foundation

extension DispatchQueue {
    /// Runs blocking `work` on this queue and returns its result to the awaiting task.
    package func perform<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            async { continuation.resume(returning: work()) }
        }
    }
}
