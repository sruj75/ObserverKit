import os

/// What the clipboard monitor must deliver.
package enum ClipboardDemand: Sendable, Equatable {
    /// Nothing: the poll only advances its watermark, so a change made now is never reported
    /// later.
    case off
    /// Events without the pasteboard string, which is never read.
    case eventsOnly
    case withContent
}

/// What the input adapters must deliver, derived from the recording options by
/// `RecorderCore.inputDemand`. Adapters read it; they never read an option themselves.
package struct InputDemand: Sendable, Equatable {
    /// `InputTap` delivers mouse moved and dragged events.
    package var mouseMoves: Bool
    package var clipboard: ClipboardDemand

    package init(mouseMoves: Bool = false, clipboard: ClipboardDemand = .withContent) {
        self.mouseMoves = mouseMoves
        self.clipboard = clipboard
    }

    package init(_ settings: RecorderSettings) {
        mouseMoves = settings.captureMouseMove
        clipboard = switch (settings.captureClipboard, settings.captureClipboardContent) {
        case (false, _): .off
        case (true, false): .eventsOnly
        case (true, true): .withContent
        }
    }
}

/// The current `InputDemand`, published by the Recorder after every options change and read by
/// the adapters on each event without waiting for an actor.
package final class InputDemandSignal: Sendable {
    private let state: OSAllocatedUnfairLock<InputDemand>

    package init(_ demand: InputDemand = InputDemand()) {
        state = OSAllocatedUnfairLock(initialState: demand)
    }

    package var current: InputDemand { state.withLock { $0 } }

    package func publish(_ demand: InputDemand) {
        state.withLock { $0 = demand }
    }
}
