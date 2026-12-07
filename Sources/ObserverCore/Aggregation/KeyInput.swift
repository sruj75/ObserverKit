/// What a key-down contributes to a typing burst.
public enum TypedKey: Sendable, Equatable {
    case text(String)
    /// Removes the last buffered character.
    case backspace
}

/// Turns a key-down into typed text, following screenpipe's rules.
///
/// Characters come from the event's unicode string, so the keyboard layout is already applied.
/// Keypad Enter reports U+0003 and so is not text, as in screenpipe. A key-down this filter
/// rejects (a Cmd/Ctrl chord, or a key with no text) is recorded as a `key` event when key
/// recording is on.
public enum TextInputFilter {
    static let backspaceKeyCode: UInt16 = 51
    static let returnKeyCode: UInt16 = 36
    static let tabKeyCode: UInt16 = 48

    /// Private-use range AppKit uses for arrow, function, and navigation keys (forward delete is U+F728).
    static let functionKeyRange: ClosedRange<UInt32> = 0xF700...0xF8FF

    /// Returns nil for keys that are not text: Cmd/Ctrl chords, control characters, and function keys.
    public static func typedKey(keyCode: UInt16, characters: String, modifiers: Modifiers) -> TypedKey? {
        if modifiers.isChord { return nil }
        if keyCode == backspaceKeyCode || characters == "\u{7F}" || characters == "\u{08}" {
            return .backspace
        }
        switch keyCode {
        case returnKeyCode: return .text("\n")
        case tabKeyCode: return .text("\t")
        default: break
        }

        var scalars = String.UnicodeScalarView()
        for scalar in characters.unicodeScalars {
            switch scalar {
            case "\r", "\n": scalars.append("\n")
            case "\t": scalars.append(scalar)
            case _ where functionKeyRange.contains(scalar.value): continue
            case _ where scalar.properties.generalCategory == .control: continue
            default: scalars.append(scalar)
            }
        }
        return scalars.isEmpty ? nil : .text(String(scalars))
    }
}

/// A clipboard operation, stored as its ASCII code in `ui_events.modifiers` (screenpipe's encoding).
public enum ClipboardOperation: Character, Sendable, CaseIterable {
    case copy = "c"
    case cut = "x"
    case paste = "v"
    /// A pasteboard change seen by the 750 ms change-count poll, whatever caused it.
    case polled = "p"

    static let copyKeyCode: UInt16 = 8
    static let cutKeyCode: UInt16 = 7
    static let pasteKeyCode: UInt16 = 9

    /// The operation for a Cmd (without Ctrl) + C, X or V key-down, or nil for any other key.
    public init?(shortcutKeyCode keyCode: UInt16, modifiers: Modifiers) {
        guard modifiers.contains(.command), !modifiers.contains(.control) else { return nil }
        switch keyCode {
        case Self.copyKeyCode: self = .copy
        case Self.cutKeyCode: self = .cut
        case Self.pasteKeyCode: self = .paste
        default: return nil
        }
    }

    /// How long to wait before reading the pasteboard: the app updates it shortly after a copy or
    /// cut; for a paste it already holds the content.
    public var readDelay: Duration {
        switch self {
        case .copy, .cut: .milliseconds(50)
        case .paste, .polled: .zero
        }
    }

    public var asciiCode: UInt8 {
        rawValue.asciiValue!
    }
}
