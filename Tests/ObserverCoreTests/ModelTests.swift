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

@Suite struct ElementContextTests {
    @Test func boundsJSONHasSpecKeyOrderAndIntegers() {
        let bounds = ElementBounds(x: 10, y: 30, width: 100, height: 20)
        #expect(bounds.jsonString == #"{"x":10,"y":30,"width":100,"height":20}"#)
    }

    @Test func boundsJSONKeepsFractionsAndNegatives() {
        let bounds = ElementBounds(x: -1440, y: 12.5, width: 0.25, height: 20)
        #expect(bounds.jsonString == #"{"x":-1440,"y":12.5,"width":0.25,"height":20}"#)
    }

    @Test func boundsJSONRoundTrips() {
        let bounds = ElementBounds(x: 10, y: 30.5, width: 100, height: 20)
        #expect(ElementBounds(jsonString: bounds.jsonString) == bounds)
        #expect(ElementBounds(jsonString: "not json") == nil)
    }

    @Test func truncatesNameDescriptionAndValue() {
        let long = String(repeating: "a", count: 600)
        let element = ElementContext(role: "AXTextField", name: long, value: long, description: long)
        #expect(element.name?.count == 200)
        #expect(element.description?.count == 200)
        #expect(element.value?.count == 500)
        #expect(element.role == "AXTextField")
    }
}

@Suite struct UIEventTests {
    @Test func eventTypeStringsMatchScreenpipe() {
        #expect(EventType.allCases.map(\.rawValue) == ["click", "text", "scroll", "app_switch", "window_focus"])
    }

    @Test func clickHasNoTextColumns() {
        let click = UIEvent(
            stamp: stamp(0), context: context(),
            kind: .click(x: 1, y: 2, button: 0, clickCount: 1, modifiers: [.command, .shift])
        )
        #expect(click.eventType == .click)
        #expect(click.textContent == nil)
        #expect(click.textLength == nil)
    }

    @Test func textEventCarriesContentAndLength() {
        let event = UIEvent(stamp: stamp(0), context: context(), kind: .text("héllo"))
        #expect(event.eventType == .text)
        #expect(event.textContent == "héllo")
        #expect(event.textLength == 5)
    }

    @Test func textLengthCountsScalarsLikeScreenpipe() {
        let event = UIEvent(stamp: stamp(0), context: context(), kind: .text("e\u{301}"))
        #expect(event.textLength == 2)
    }

    @Test func appSwitchStoresNameInTextContent() {
        let event = UIEvent.appSwitch(appName: "Mail", pid: 42, stamp: stamp(0))
        #expect(event.eventType == .appSwitch)
        #expect(event.textContent == "Mail")
        #expect(event.context.appName == "Mail")
        #expect(event.context.appPID == 42)
    }

    @Test func windowFocusTruncatesTitleIntoBothFields() {
        let title = String(repeating: "t", count: 250)
        let event = UIEvent.windowFocus(title: title, context: context(window: "old"), stamp: stamp(0))
        #expect(event.eventType == .windowFocus)
        #expect(event.textContent?.count == 200)
        #expect(event.context.windowTitle == event.textContent)
    }

    @Test func eachEventGetsItsOwnToken() {
        let a = UIEvent.appSwitch(appName: "Mail", pid: 1, stamp: stamp(0))
        let b = UIEvent.appSwitch(appName: "Mail", pid: 1, stamp: stamp(0))
        #expect(a.token != b.token)
    }
}
