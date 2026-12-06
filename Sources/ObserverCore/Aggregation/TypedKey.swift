/// What a key-down contributes to a typing burst.
public enum TypedKey: Sendable, Equatable {
    case text(String)
    /// Removes the last buffered character.
    case backspace
}

/// Turns a key-down into typed text, following screenpipe's rules.
///
/// Characters come from the event's unicode string, so the keyboard layout is already applied.
public enum TextInputFilter {
    static let backspaceKeyCode: UInt16 = 51
    static let returnKeyCode: UInt16 = 36
    static let keypadEnterKeyCode: UInt16 = 76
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
        case returnKeyCode, keypadEnterKeyCode: return .text("\n")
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
