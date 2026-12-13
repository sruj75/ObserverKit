import Foundation

/// Why a frame was captured, stored in `frames.capture_trigger`.
package enum CaptureTrigger: String, Sendable, CaseIterable {
    case appSwitch = "app_switch"
    case windowFocus = "window_focus"
    case click
    case typingPause = "typing_pause"
    case scrollStop = "scroll_stop"
    case keyPress = "key_press"
    case clipboard
    /// The screen changed without input (see `VisualChangeProbe`). Like `click`, it is no checkpoint.
    case visualChange = "visual_change"
    case idle
    case manual

    /// Context-defining checkpoints: they bypass both the 200 ms debounce and content dedup.
    package var isHardCheckpoint: Bool {
        switch self {
        case .appSwitch, .windowFocus, .scrollStop, .idle, .manual: true
        case .click, .typingPause, .keyPress, .clipboard, .visualChange: false
        }
    }

    /// Checkpoints fired from a keystroke or paste stream: they bypass the 200 ms debounce but are
    /// held to their own 1.5 s floor and stay dedup-eligible.
    package var isSoftCheckpoint: Bool {
        switch self {
        case .typingPause, .keyPress, .clipboard: true
        case .appSwitch, .windowFocus, .click, .scrollStop, .visualChange, .idle, .manual: false
        }
    }

    package var isCheckpoint: Bool { isHardCheckpoint || isSoftCheckpoint }
}

/// A capture request: the trigger plus the tokens of the `UIEvent`s that caused it.
/// Internal triggers carry no tokens.
package struct TriggerRequest: Sendable, Equatable {
    package var trigger: CaptureTrigger
    package var tokens: [UUID]

    package init(_ trigger: CaptureTrigger, tokens: [UUID] = []) {
        self.trigger = trigger
        self.tokens = tokens
    }

    /// Reduces requests drained together to one: the latest checkpoint wins (otherwise the latest
    /// trigger), so a trailing click can't swallow a clipboard or focus checkpoint. Every token is
    /// kept, in arrival order. Nil for an empty batch.
    package static func merge(_ batch: some Sequence<TriggerRequest>) -> TriggerRequest? {
        var trigger: CaptureTrigger?
        var tokens: [UUID] = []
        for request in batch {
            tokens += request.tokens
            if request.trigger.isCheckpoint || trigger?.isCheckpoint != true {
                trigger = request.trigger
            }
        }
        return trigger.map { TriggerRequest($0, tokens: tokens) }
    }
}
