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
