import Testing
@testable import ObserverCore

@Suite struct TextInputFilterTests {
    private func key(_ characters: String, keyCode: UInt16 = 0, _ modifiers: Modifiers = []) -> TypedKey? {
        TextInputFilter.typedKey(keyCode: keyCode, characters: characters, modifiers: modifiers)
    }

    @Test func plainCharactersAreText() {
        #expect(key("a") == .text("a"))
        #expect(key("A", [.shift]) == .text("A"))
        #expect(key("é", [.option]) == .text("é"))
        #expect(key(" ", keyCode: 49) == .text(" "))
    }

    @Test func returnAndEnterBecomeNewline() {
        #expect(key("\r", keyCode: 36) == .text("\n"))
        #expect(key("\r", keyCode: 999) == .text("\n"))
    }

    /// Keypad Enter reports U+0003; screenpipe does not add it to text either.
    @Test func keypadEnterIsNotText() {
        #expect(key("\u{03}", keyCode: 76) == nil)
    }

    @Test func tabStaysTab() {
        #expect(key("\t", keyCode: 48) == .text("\t"))
    }

    @Test func backspaceByKeyCodeOrCharacter() {
        #expect(key("\u{7F}", keyCode: 51) == .backspace)
        #expect(key("", keyCode: 51) == .backspace)
        #expect(key("\u{7F}", keyCode: 999) == .backspace)
        #expect(key("\u{08}", keyCode: 999) == .backspace)
    }

    @Test(arguments: ["\u{1B}", "\u{00}", "\u{01}", "\u{1F}", "\u{85}", ""])
    func controlCharactersAreDropped(characters: String) {
        #expect(key(characters, keyCode: 53) == nil)
    }

    @Test(arguments: ["\u{F700}", "\u{F702}", "\u{F728}", "\u{F8FF}"])
    func functionKeyRangeIsDropped(characters: String) {
        #expect(key(characters, keyCode: 123) == nil)
    }

    @Test func charactersJustOutsideFunctionRangeAreKept() {
        #expect(key("\u{F6FF}") == .text("\u{F6FF}"))
        #expect(key("\u{F900}") == .text("\u{F900}"))
    }

    @Test func cmdSIsNotText() {
        #expect(key("s", keyCode: 1, [.command]) == nil)
        #expect(key("S", keyCode: 1, [.command, .shift]) == nil)
    }

    @Test func ctrlChordsAndChordedBackspaceAreNotText() {
        #expect(key("\u{01}", keyCode: 0, [.control]) == nil)
        #expect(key("\u{7F}", keyCode: 51, [.command]) == nil)
    }

    @Test func mixedStringKeepsOnlyPrintableScalars() {
        #expect(key("a\u{1B}b\u{F700}") == .text("ab"))
    }
}
