import ObserverCore

/// What the observer records besides frames and the always-on events (`app_switch`,
/// `window_focus`, `click`, `scroll`). Set all at once with `Observer.setRecordingOptions(_:)`.
public struct RecordingOptions: Sendable, Equatable {
    /// `text` events: what was typed, one row per burst, with PII redacted. Default on.
    public var typedText: Bool
    /// `key` events for keys that type no text (shortcuts, arrows, Escape, function keys). Return
    /// and Tab are part of the `text` burst. Default off.
    public var keystrokes: Bool
    /// `move` events, throttled. Default off.
    public var mouseMoves: Bool
    /// `clipboard` events for copy, cut, paste and other pasteboard changes. Default on.
    public var clipboard: Bool
    /// The copied text on `clipboard` events. Without it the pasteboard string is never read.
    /// Default on; has no effect while `clipboard` is off.
    public var clipboardContent: Bool

    public init(
        typedText: Bool = true, keystrokes: Bool = false, mouseMoves: Bool = false,
        clipboard: Bool = true, clipboardContent: Bool = true
    ) {
        self.typedText = typedText
        self.keystrokes = keystrokes
        self.mouseMoves = mouseMoves
        self.clipboard = clipboard
        self.clipboardContent = clipboardContent
    }
}

/// A permission the observer needs from the user.
public enum Permission: Sendable, CaseIterable {
    /// Required for any recording: without it no events and no frames are written.
    case accessibility
    /// The event tap: without it no typing, keystrokes, mouse moves or scrolls are recorded.
    case inputMonitoring
    /// Screenshots and OCR: without it frames are stored without either.
    case screenRecording
    /// Automation for each running Chrome-based browser, so it can be asked which of its windows
    /// are incognito. Without it those windows are found only by their title.
    case browserCheck
}

public enum PermissionState: Sendable {
    case granted
    case notGranted
    /// Screen Recording only: granted, but it takes effect after the host app relaunches.
    case needsRelaunch
    /// The browser check only: no Chrome-based browser is running, so there is nothing to ask.
    case unavailable
}

/// What `Observer.status` reports.
public struct ObserverStatus: Sendable, Equatable {
    public var isPaused: Bool
    public var options: RecordingOptions
    private var permissions: [Permission: PermissionState]

    public subscript(_ permission: Permission) -> PermissionState {
        permissions[permission] ?? .notGranted
    }

    init(_ state: ObserverState) {
        isPaused = state.paused
        options = RecordingOptions(state.settings)
        permissions = Dictionary(uniqueKeysWithValues: Permission.allCases.map { permission in
            (permission, PermissionState(state.grant(for: permission.inner)))
        })
    }
}

// MARK: Mapping to the inner types

extension RecordingOptions {
    init(_ settings: RecorderSettings) {
        self.init(
            typedText: settings.recordTypedText, keystrokes: settings.captureKeystrokes,
            mouseMoves: settings.captureMouseMove, clipboard: settings.captureClipboard,
            clipboardContent: settings.captureClipboardContent)
    }

    var recorderSettings: RecorderSettings {
        RecorderSettings(
            recordTypedText: typedText, captureKeystrokes: keystrokes, captureMouseMove: mouseMoves,
            captureClipboard: clipboard, captureClipboardContent: clipboardContent)
    }
}

extension Permission {
    var inner: StatusPermission {
        switch self {
        case .accessibility: .system(.accessibility)
        case .inputMonitoring: .system(.inputMonitoring)
        case .screenRecording: .system(.screenRecording)
        case .browserCheck: .browserCheck
        }
    }
}

extension PermissionState {
    init(_ grant: PermissionGrant) {
        self = switch grant {
        case .granted: .granted
        case .notGranted: .notGranted
        case .needsRelaunch: .needsRelaunch
        case .unavailable: .unavailable
        }
    }
}
