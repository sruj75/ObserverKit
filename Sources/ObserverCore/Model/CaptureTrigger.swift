import Foundation

/// Why a frame was captured: `frames.capture_trigger`, named as screenpipe's `CaptureTrigger::as_str`.
public enum CaptureTrigger: String, Sendable, CaseIterable {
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

    /// Context-defining checkpoints that bypass both the 200 ms debounce and content dedup
    /// (screenpipe's `is_hard_checkpoint_trigger`).
    public var isHardCheckpoint: Bool {
        switch self {
        case .appSwitch, .windowFocus, .scrollStop, .idle, .manual: true
        case .click, .typingPause, .keyPress, .clipboard, .visualChange: false
        }
    }

    /// Checkpoints fired from a raw keystroke/paste stream: they bypass the 200 ms debounce but are
    /// held to their own 1.5 s floor and stay dedup-eligible (screenpipe's `is_soft_checkpoint_trigger`).
    public var isSoftCheckpoint: Bool {
        switch self {
        case .typingPause, .keyPress, .clipboard: true
        case .appSwitch, .windowFocus, .click, .scrollStop, .visualChange, .idle, .manual: false
        }
    }

    /// Hard or soft checkpoint (screenpipe's `is_workflow_checkpoint_trigger`).
    public var isCheckpoint: Bool { isHardCheckpoint || isSoftCheckpoint }
}

/// A capture request: the trigger plus the tokens of the `UIEvent`s that caused it
/// (screenpipe's `CaptureTriggerMsg` with its correlation ids). Internal triggers carry no tokens.
public struct TriggerRequest: Sendable, Equatable {
    public var trigger: CaptureTrigger
    public var tokens: [UUID]

    public init(_ trigger: CaptureTrigger, tokens: [UUID] = []) {
        self.trigger = trigger
        self.tokens = tokens
    }

    /// Reduces a burst of requests drained together to one, as screenpipe's `reduce_drained_triggers`:
    /// the latest checkpoint wins (otherwise the latest trigger), so a trailing click cannot swallow
    /// a clipboard or focus checkpoint, and every token is kept in arrival order.
    /// Returns nil for an empty batch.
    public static func merge(_ batch: some Sequence<TriggerRequest>) -> TriggerRequest? {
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
