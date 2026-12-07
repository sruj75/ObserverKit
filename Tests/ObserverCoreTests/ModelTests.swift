import Foundation
import Testing
@testable import ObserverCore

@Suite struct ModifiersTests {
    @Test(arguments: [
        (UInt64(0x0002_0000), UInt8(1)),   // shift
        (UInt64(0x0004_0000), UInt8(2)),   // control
        (UInt64(0x0008_0000), UInt8(4)),   // option
        (UInt64(0x0010_0000), UInt8(8)),   // command
        (UInt64(0x0001_0000), UInt8(16)),  // caps lock
        (UInt64(0x0080_0000), UInt8(32)),  // fn
    ])
    func mapsEachCGFlag(cgFlag: UInt64, expected: UInt8) {
        #expect(Modifiers(cgEventFlags: cgFlag).rawValue == expected)
    }

    @Test func cmdShiftIsNine() {
        #expect(Modifiers(cgEventFlags: 0x0010_0000 | 0x0002_0000).rawValue == 9)
    }

    @Test func ignoresUnrelatedFlagBits() {
        // Non-coalesced (0x100) and numeric pad (0x200000) bits are not modifiers.
        #expect(Modifiers(cgEventFlags: 0x0000_0100 | 0x0020_0000) == [])
    }

    @Test func chordMeansCommandOrControl() {
        #expect(Modifiers.command.isChord)
        #expect(Modifiers.control.isChord)
        #expect(!Modifiers([.shift, .option, .capsLock, .function]).isChord)
    }
}

@Suite struct ScreenpipeTextTests {
    /// screenpipe `test_truncate`.
    @Test func truncateMatchesScreenpipe() {
        #expect("hello".truncatedUTF8(maxBytes: 10) == "hello")
        #expect("hello world".truncatedUTF8(maxBytes: 8) == "hello...")
    }

    @Test func truncateKeepsTextAtExactlyTheLimit() {
        #expect("hello".truncatedUTF8(maxBytes: 5) == "hello")
    }

    @Test func truncateCountsBytesAndNeverSplitsACharacter() {
        // "é" is 2 bytes, "👍" is 4: budget 10 - 3 = 7 bytes fits "éé" (4) + "a" (1) but not "👍".
        #expect("ééa👍👍".truncatedUTF8(maxBytes: 10) == "ééa...")
        // 200-byte limit keeps at most 197 bytes of 3-byte CJK characters: 65 characters.
        let cjk = String(repeating: "漢", count: 100)
        let cut = cjk.truncatedUTF8(maxBytes: 200)
        #expect(cut == String(repeating: "漢", count: 65) + "...")
        #expect(cut.utf8.count <= 200)
    }

    @Test func jsonStringEscapesLikeSerde() {
        #expect(ScreenpipeJSON.string(#"a"b\c"#) == #""a\"b\\c""#)
        #expect(ScreenpipeJSON.string("\n\r\t\u{08}\u{0C}") == #""\n\r\t\b\f""#)
        #expect(ScreenpipeJSON.string("\u{01}\u{1F}") == #""\u0001\u001f""#)
        #expect(ScreenpipeJSON.string("a/b é 👍") == "\"a/b é 👍\"")
    }
}

@Suite struct ElementContextTests {
    @Test func boundsJSONMatchesScreenpipe() {
        let bounds = ElementBounds(x: 10, y: 30, width: 100, height: 20)
        #expect(bounds.jsonString == #"{"x":10.0,"y":30.0,"width":100.0,"height":20.0}"#)
    }

    @Test func boundsJSONKeepsFractionsAndNegatives() {
        let bounds = ElementBounds(x: -1440, y: 12.5, width: 0.25, height: 20)
        #expect(bounds.jsonString == #"{"x":-1440.0,"y":12.5,"width":0.25,"height":20.0}"#)
    }

    @Test func boundsJSONWritesNullForNonFinite() {
        let bounds = ElementBounds(x: .nan, y: .infinity, width: 1, height: 1)
        #expect(bounds.jsonString == #"{"x":null,"y":null,"width":1.0,"height":1.0}"#)
    }

    @Test func truncatesByBytesWithClickAndFocusedValueLimits() {
        let long = String(repeating: "a", count: 1_500)
        let click = ElementContext(role: "AXTextField", name: long, value: long, description: long)
        #expect(click.name == String(repeating: "a", count: 197) + "...")
        #expect(click.description?.utf8.count == 200)
        #expect(click.value?.utf8.count == 500)

        let focused = ElementContext(role: "AXTextArea", value: long, maxValueBytes: ElementContext.maxFocusedValueBytes)
        #expect(focused.value?.utf8.count == 1_000)
    }

    /// Screenpipe truncates first, then redacts (`macos.rs` click value path); name and
    /// description are not redacted, ancestor names are.
    @Test func redactsValueAfterTruncationAndAncestorNames() {
        var seen: [String] = []
        let element = ElementContext(
            role: "AXTextField", name: "secret name", value: String(repeating: "v", count: 600),
            ancestors: [AncestorHop(role: "AXWindow", name: "secret window")],
            redact: { seen.append($0); return "[R]" }
        )
        #expect(seen.first?.utf8.count == 500)
        #expect(element.value == "[R]")
        #expect(element.name == "secret name")
        #expect(element.ancestors == [AncestorHop(role: "AXWindow", name: "[R]")])
    }

    /// screenpipe `ancestors_to_json_is_root_first_and_skips_empty_names`.
    @Test func ancestorsAreRootFirstAndSkipEmptyNames() {
        let chain = [
            AncestorHop(role: "AXGroup"),
            AncestorHop(role: "AXToolbar", name: "  "),
            AncestorHop(role: "AXWindow", name: "Inbox"),
        ]
        #expect(
            ElementContext.ancestorsJSON(leafFirst: chain)
                == #"[{"role":"AXWindow","name":"Inbox"},{"role":"AXToolbar"},{"role":"AXGroup"}]"#
        )
    }

    /// screenpipe `ancestors_to_json_drops_middle_on_overflow_keeping_root_and_leaf`.
    @Test func ancestorsDropMiddleOnOverflow() throws {
        let chain = (0..<20).map { AncestorHop(role: "AXLevel\($0)") }
        let json = try #require(ElementContext.ancestorsJSON(leafFirst: chain, maxHops: 6))
        #expect(json == #"[{"role":"AXLevel19"},{"role":"AXLevel18"},{"role":"AXLevel17"},{"role":"AXLevel2"},{"role":"AXLevel1"},{"role":"AXLevel0"}]"#)
    }

    @Test func ancestorsKeepSixAndSixAtDefaultLimit() throws {
        let chain = (0..<20).map { AncestorHop(role: "L\($0)") }
        let json = try #require(ElementContext.ancestorsJSON(leafFirst: chain))
        let roles = try JSONDecoder().decode([[String: String]].self, from: Data(json.utf8)).map { $0["role"]! }
        #expect(roles == ["L19", "L18", "L17", "L16", "L15", "L14", "L5", "L4", "L3", "L2", "L1", "L0"])
    }

    /// screenpipe `ancestors_to_json_caps_names_and_handles_empty_chain`.
    @Test func ancestorsCapNamesAndHandleEmptyChain() throws {
        #expect(ElementContext.ancestorsJSON(leafFirst: []) == nil)
        #expect(ElementContext.ancestorsJSON(leafFirst: [AncestorHop(role: "AXWindow")], maxHops: 0) == nil)
        let long = String(repeating: "x", count: 300)
        let json = try #require(ElementContext.ancestorsJSON(leafFirst: [AncestorHop(role: "AXWindow", name: long)]))
        #expect(json == #"[{"role":"AXWindow","name":""# + String(repeating: "x", count: 80) + #""}]"#)
    }

    @Test func ancestorNamesAreTrimmedAndEscaped() {
        let json = ElementContext.ancestorsJSON(leafFirst: [AncestorHop(role: "AXWindow", name: "  Say \"hi\"\n ")])
        #expect(json == #"[{"role":"AXWindow","name":"Say \"hi\""}]"#)
    }
}

@Suite struct UIEventColumnsTests {
    @Test func eventTypeStringsMatchScreenpipe() {
        #expect(EventType.allCases.map(\.rawValue)
            == ["click", "move", "scroll", "key", "text", "app_switch", "window_focus", "clipboard"])
    }

    @Test func clickColumns() {
        let element = ElementContext(
            role: "AXButton", name: "Send",
            bounds: ElementBounds(x: 10, y: 30, width: 100, height: 20),
            ancestors: [AncestorHop(role: "AXToolbar"), AncestorHop(role: "AXWindow", name: "Inbox")]
        )
        let event = UIEvent.click(
            x: 500, y: 300, button: 0, clickCount: 2, modifiers: [.command, .shift],
            appName: "Mail", windowTitle: "Inbox", browserURL: nil, element: element, stamp: stamp(7)
        )
        let row = event.columns
        #expect(row.eventType == .click)
        #expect((row.x, row.y, row.button, row.clickCount, row.modifiers) == (500, 300, 0, 2, 9))
        #expect(row.textContent == nil && row.textLength == nil && row.appPID == nil)
        #expect(row.appName == "Mail" && row.windowTitle == "Inbox")
        #expect(row.elementRole == "AXButton" && row.elementName == "Send")
        #expect(row.elementBounds == #"{"x":10.0,"y":30.0,"width":100.0,"height":20.0}"#)
        #expect(row.elementAncestors == #"[{"role":"AXWindow","name":"Inbox"},{"role":"AXToolbar"}]"#)
        #expect(row.relativeMs == 7 && row.sessionID == testSession)
    }

    @Test func clickKeepsBrowserURLAndTruncatesTitle() {
        let event = UIEvent.click(
            x: 0, y: 0, button: 1, clickCount: 1, modifiers: [],
            appName: "Safari", windowTitle: String(repeating: "t", count: 250),
            browserURL: "https://example.com", element: nil, stamp: stamp(0)
        )
        #expect(event.columns.browserURL == "https://example.com")
        #expect(event.columns.windowTitle == String(repeating: "t", count: 197) + "...")
    }

    @Test func onlyClicksCarryBrowserURL() {
        let text = UIEvent(stamp: stamp(0), context: context("Safari"), kind: .text("hi"))
        #expect(text.columns.browserURL == nil)
    }

    @Test func textLengthIsUTF8Bytes() {
        let accented = UIEvent(stamp: stamp(0), context: context(), kind: .text("héllo"))
        #expect(accented.columns.textContent == "héllo")
        #expect(accented.columns.textLength == 6)
        let emoji = UIEvent(stamp: stamp(0), context: context(), kind: .text("👍"))
        #expect(emoji.columns.textLength == 4)
    }

    @Test func appSwitchIsTheOnlyRowWithAppPID() {
        let row = UIEvent.appSwitch(name: "Mail", pid: 42, stamp: stamp(0)).columns
        #expect(row.eventType == .appSwitch)
        #expect(row.textContent == "Mail" && row.textLength == 4)
        #expect(row.appName == "Mail" && row.appPID == 42)
        #expect(row.windowTitle == nil)
        #expect(row.elementRole == nil && row.elementAncestors == nil)
    }

    @Test func appSwitchCarriesFocusedElement() {
        let focused = ElementContext(role: "AXTextField", name: "To:", maxValueBytes: ElementContext.maxFocusedValueBytes)
        let row = UIEvent.appSwitch(name: "Mail", pid: 42, element: focused, stamp: stamp(0)).columns
        #expect(row.elementRole == "AXTextField" && row.elementName == "To:")
    }

    @Test func windowFocusUsesTitleOrFallsBackToAppName() {
        let titled = UIEvent.windowFocus(app: "Safari", title: "Docs", stamp: stamp(0)).columns
        #expect((titled.appName, titled.windowTitle, titled.textContent, titled.textLength) == ("Safari", "Docs", "Docs", 4))

        let untitled = UIEvent.windowFocus(app: "Finder", title: nil, stamp: stamp(0)).columns
        #expect(untitled.windowTitle == nil)
        #expect(untitled.textContent == "Finder")
    }

    @Test func windowFocusTruncatesTitleTo200Bytes() {
        let row = UIEvent.windowFocus(app: "Safari", title: String(repeating: "é", count: 150), stamp: stamp(0)).columns
        #expect(row.windowTitle?.utf8.count == 199)  // 98 × 2 bytes + "..."
        #expect(row.textContent == row.windowTitle)
    }

    @Test func clipboardStoresOperationInModifiersAndContentInText() {
        let row = UIEvent.clipboard(.copy, content: "hello", context: context(), stamp: stamp(0)).columns
        #expect(row.eventType == .clipboard)
        #expect(row.modifiers == 99)
        #expect(row.textContent == "hello" && row.textLength == 5)

        let noContent = UIEvent.clipboard(.paste, content: nil, context: context(), stamp: stamp(0)).columns
        #expect(noContent.modifiers == 118)
        #expect(noContent.textContent == nil && noContent.textLength == nil)
    }

    @Test func clipboardRedactsAfterTruncation() {
        var redactedInput: String?
        let event = UIEvent.clipboard(
            .copy, content: String(repeating: "x", count: 1_200), context: context(), stamp: stamp(0),
            redact: { redactedInput = $0; return "[EMAIL]" }
        )
        #expect(redactedInput?.utf8.count == 1_000)
        #expect(event.columns.textContent == "[EMAIL]")
    }

    @Test func typedTextRedactionKeepsToken() {
        let event = UIEvent(stamp: stamp(0), context: context(), kind: .text("mail jane@example.com"))
        let redacted = event.redactingText { $0.replacingOccurrences(of: "jane@example.com", with: "[EMAIL]") }
        #expect(redacted.kind == .text("mail [EMAIL]"))
        #expect(redacted.token == event.token)
        #expect(redacted.columns.textLength == 12)

        let move = UIEvent(stamp: stamp(0), context: context(), kind: .move(x: 1, y: 1))
        #expect(move.redactingText { _ in "x" } == move)
    }

    @Test func clipboardContentIsTruncatedTo1000Bytes() {
        let event = UIEvent.clipboard(.polled, content: String(repeating: "x", count: 5_000), context: context(), stamp: stamp(0))
        #expect(event.columns.textContent?.utf8.count == 1_000)
        #expect(event.columns.modifiers == 112)
    }

    @Test func keyMoveAndScrollColumns() {
        let key = UIEvent(stamp: stamp(0), context: context(), kind: .key(keyCode: 1, modifiers: .command)).columns
        #expect((key.keyCode, key.modifiers) == (1, 8))
        #expect(key.x == nil && key.textContent == nil)

        let move = UIEvent(stamp: stamp(0), context: context(), kind: .move(x: 3, y: 4)).columns
        #expect((move.x, move.y) == (3, 4))
        #expect(move.modifiers == nil)

        let scroll = UIEvent(stamp: stamp(0), context: context(), kind: .scroll(x: 10, y: 20, deltaX: -3, deltaY: -120)).columns
        #expect((scroll.x, scroll.y, scroll.deltaX, scroll.deltaY) == (10, 20, -3, -120))
    }

    @Test func eachEventGetsItsOwnToken() {
        let a = UIEvent.appSwitch(name: "Mail", pid: 1, stamp: stamp(0))
        let b = UIEvent.appSwitch(name: "Mail", pid: 1, stamp: stamp(0))
        #expect(a.token != b.token)
    }
}
