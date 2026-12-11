import os

/// What the capture loop reads from the Recorder on every pass without waiting for its actor:
/// whether recording is on, and the last key-down (the visual check's quiet window).
/// The Recorder writes it after every change.
final class RecordingSignals: Sendable {
    private struct State {
        var isRecording: Bool
        var lastKeyDownAt: ContinuousClock.Instant?
    }

    private let state: OSAllocatedUnfairLock<State>

    init(isRecording: Bool) {
        state = OSAllocatedUnfairLock(initialState: State(isRecording: isRecording))
    }

    var isRecording: Bool { state.withLock { $0.isRecording } }
    var lastKeyDownAt: ContinuousClock.Instant? { state.withLock { $0.lastKeyDownAt } }

    func publish(isRecording: Bool, lastKeyDownAt: ContinuousClock.Instant?) {
        state.withLock { $0 = State(isRecording: isRecording, lastKeyDownAt: lastKeyDownAt) }
    }
}

/// Runs `work`, giving up after `limit`: nil on timeout or error. The work is abandoned, not
/// cancelled, because ScreenCaptureKit and AX calls ignore cancellation; callers make sure a late
/// result has no effect.
func withDeadline<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async -> T? {
    let finished = OSAllocatedUnfairLock(initialState: false)
    let claim: @Sendable () -> Bool = { finished.withLock { done in defer { done = true }; return !done } }
    return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
        let timer = Task {
            try? await Task.sleep(for: limit)
            if claim() { continuation.resume(returning: nil) }
        }
        Task {
            let value = try? await work()
            if claim() {
                timer.cancel()
                continuation.resume(returning: value)
            }
        }
    }
}
