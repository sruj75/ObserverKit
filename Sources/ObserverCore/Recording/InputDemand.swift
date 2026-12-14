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
///
/// It also counts how often clipboard was turned back on (`clipboardResumes`), so the clipboard
/// poll can tell that a switch happened between two ticks, however short the off period was.
package final class InputDemandSignal: Sendable {
    private struct State {
        var demand: InputDemand
        var clipboardResumes: UInt64 = 0
    }

    private let state: OSAllocatedUnfairLock<State>

    package init(_ demand: InputDemand = InputDemand()) {
        state = OSAllocatedUnfairLock(initialState: State(demand: demand))
    }

    package var current: InputDemand { state.withLock { $0.demand } }

    /// The demand and the number of off-to-on clipboard switches so far, read together.
    package var clipboardState: (demand: ClipboardDemand, resumes: UInt64) {
        state.withLock { ($0.demand.clipboard, $0.clipboardResumes) }
    }

    package func publish(_ demand: InputDemand) {
        state.withLock {
            if $0.demand.clipboard == .off && demand.clipboard != .off { $0.clipboardResumes += 1 }
            $0.demand = demand
        }
    }
}
