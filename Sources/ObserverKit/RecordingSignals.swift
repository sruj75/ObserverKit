import os

/// What the capture loop reads from the Recorder on every pass without waiting for its actor:
/// whether recording is on. The Recorder writes it after every change.
final class RecordingSignals: Sendable {
    private let state: OSAllocatedUnfairLock<Bool>

    init(isRecording: Bool) {
        state = OSAllocatedUnfairLock(initialState: isRecording)
    }

    var isRecording: Bool { state.withLock { $0 } }

    func publish(isRecording: Bool) {
        state.withLock { $0 = isRecording }
    }
}
