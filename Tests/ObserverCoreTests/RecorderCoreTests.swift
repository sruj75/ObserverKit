import Foundation
import Testing
@testable import ObserverCore

@Suite struct RecorderCoreTests {
    let t0 = ContinuousClock.now
    let d0 = Date(timeIntervalSince1970: 1_800_000_000)
    let notes = FocusSnapshot(generation: 1, pid: 10, appName: "Notes", windowTitle: "Doc")

    private func at(_ ms: Int) -> ContinuousClock.Instant { t0 + .milliseconds(ms) }
    private func date(_ ms: Int) -> Date { d0.addingTimeInterval(Double(ms) / 1000) }

    private func core(_ settings: RecorderSettings = RecorderSettings(), paused: Bool = false) -> RecorderCore {
        RecorderCore(settings: settings, userPaused: paused, now: d0)
    }

    private func input(_ kind: RawInput.Kind, ms: Int, modifiers: Modifiers = [], focus: FocusSnapshot? = nil,
                       x: Double = 100, y: Double = 200, targetPID: Int32 = 10) -> RawInput {
        RawInput(kind: kind, x: x, y: y, modifiers: modifiers, targetPID: targetPID,
                 uptime: at(ms), timestamp: date(ms), focus: focus ?? notes)
    }

    private func key(_ characters: String, code: UInt16 = 0, ms: Int, modifiers: Modifiers = [], focus: FocusSnapshot? = nil) -> RawInput {
        input(.keyDown(keyCode: code, characters: characters), ms: ms, modifiers: modifiers, focus: focus)
    }

    /// Types `text` 50 ms apart and returns everything emitted, including the idle flush.
    private func type(_ text: String, into recorder: inout RecorderCore, startMs: Int = 0, focus: FocusSnapshot? = nil) -> [RecorderOutput] {
        var outputs: [RecorderOutput] = []
        var ms = startMs
        for character in text {
            outputs += recorder.input(key(String(character), ms: ms, focus: focus))
            ms += 50
        }
        return outputs + recorder.flushDue(now: at(ms + 300))
    }

    private func events(_ outputs: [RecorderOutput]) -> [UIEvent] {
        outputs.compactMap { if case .event(let event) = $0 { event } else { nil } }
    }

    private func triggers(_ outputs: [RecorderOutput]) -> [TriggerRequest] {
        outputs.compactMap { if case .trigger(let request) = $0 { request } else { nil } }
    }

    // MARK: Event types and settings

    @Test func defaultSettingsRecordNoMoveOrKey() {
        var recorder = core()
        let outputs = recorder.input(key("\t", code: 48, ms: 0, modifiers: .command))  // Cmd+Tab
            + recorder.input(input(.mouseMoved, ms: 10, x: 300, y: 300))
        #expect(events(outputs).isEmpty)
        #expect(triggers(outputs).isEmpty)
    }

    @Test func optInRecordsKeyAndMove() throws {
        var recorder = core(RecorderSettings(captureKeystrokes: true, captureMouseMove: true))
        let keyOutputs = recorder.input(key("s", code: 1, ms: 0, modifiers: .command))
        let keyEvent = try #require(events(keyOutputs).first)
        #expect(keyEvent.kind == .key(keyCode: 1, modifiers: .command))
        #expect(keyEvent.columns.modifiers == 8)
        #expect(triggers(keyOutputs) == [TriggerRequest(.keyPress, tokens: [keyEvent.token])])

        let moveOutputs = recorder.input(input(.mouseMoved, ms: 10, x: 50, y: 0))
        #expect(events(moveOutputs).map(\.kind) == [.move(x: 50, y: 0)])
        #expect(triggers(moveOutputs).isEmpty)
        // 3 points of jitter is not a move.
        #expect(events(recorder.input(input(.mouseMoved, ms: 20, x: 53, y: 0))).isEmpty)
    }

    @Test func shortcutIsNotText() {
        var recorder = core()
        var outputs = recorder.input(key("a", ms: 0))
        outputs += recorder.input(key("s", code: 1, ms: 50, modifiers: .command))
        outputs += recorder.input(key("b", ms: 100))
        outputs += recorder.flushDue(now: at(400))
        #expect(events(outputs).map(\.kind) == [.text("ab")])
    }

    // MARK: Typing

    @Test func typingWithCorrection() {
        var recorder = core()
        var outputs: [RecorderOutput] = []
        for (i, character) in ["h", "e", "l", "o", "\u{7F}", "l", "o"].enumerated() {
            outputs += recorder.input(key(character, code: character == "\u{7F}" ? 51 : 0, ms: i * 50))
        }
        #expect(recorder.deadline == at(300 + 300))
        outputs += recorder.flushDue(now: at(600))
        let text = events(outputs)
        #expect(text.map(\.kind) == [.text("hello")])
        #expect(text.first?.columns.textLength == 5)
        #expect(triggers(outputs) == [TriggerRequest(.typingPause, tokens: [text[0].token])])
    }

    @Test func windowSwitchSplitsBurst() {
        var recorder = core()
        let other = FocusSnapshot(generation: 2, pid: 10, appName: "Notes", windowTitle: "Other")
        var outputs = type("abc", into: &recorder)
        outputs += type("def", into: &recorder, startMs: 1000, focus: other)
        let text = events(outputs)
        #expect(text.map(\.kind) == [.text("abc"), .text("def")])
        #expect(text.map(\.context.windowTitle) == ["Doc", "Other"])
    }

    @Test func typedTextIsRedacted() {
        var recorder = core()
        let outputs = type("mail me at jane@example.com", into: &recorder)
        #expect(events(outputs).map(\.kind) == [.text("mail me at [EMAIL]")])
    }

    @Test func typedTextOffStillRequestsTypingPause() {
        var recorder = core(RecorderSettings(recordTypedText: false))
        let outputs = type("secret", into: &recorder)
        #expect(events(outputs).isEmpty)
        #expect(triggers(outputs) == [TriggerRequest(.typingPause)])
    }

    @Test func keysAreAttributedToTheFocusAtInputTime() {
        var recorder = core()
        let safari = FocusSnapshot(generation: 5, pid: 20, appName: "Safari", windowTitle: "Page")
        let outputs = type("hi", into: &recorder, focus: safari)
        let event = events(outputs).first
        #expect(event?.context == EventContext(appName: "Safari", windowTitle: "Page"))
        #expect(event?.columns.appPID == nil)
        #expect(event?.columns.browserURL == nil)
    }

    // MARK: Scroll

    @Test func scrollGestureEndsWithScrollStop() {
        var recorder = core()
        var outputs: [RecorderOutput] = []
        for i in 0..<30 {
            outputs += recorder.input(input(.scroll(deltaX: 0, deltaY: -2), ms: i * 10))
        }
        outputs += recorder.flushDue(now: at(290 + 400))
        let scroll = events(outputs)
        #expect(scroll.map(\.kind) == [.scroll(x: 100, y: 200, deltaX: 0, deltaY: -60)])
        #expect(triggers(outputs) == [TriggerRequest(.scrollStop, tokens: [scroll[0].token])])
    }

    @Test func backgroundScrollIsUnattributed() {
        var recorder = core()
        var outputs = recorder.input(input(.scroll(deltaX: 0, deltaY: 3), ms: 0, targetPID: 99))
        outputs += recorder.flushAll()
        #expect(events(outputs).first?.context == EventContext())
    }

    // MARK: Clipboard

    @Test func copyShortcutRequestsTheClipboard() {
        var recorder = core()
        let outputs = recorder.input(key("c", code: 8, ms: 0, modifiers: .command))
        #expect(outputs == [.clipboardRequest(.copy)])
        var off = core(RecorderSettings(captureClipboard: false))
        #expect(off.input(key("c", code: 8, ms: 0, modifiers: .command)).isEmpty)
    }

    @Test func clipboardEvent() throws {
        var recorder = core()
        let outputs = recorder.clipboard(.copy, text: "hello", focus: notes, timestamp: date(10))
        let event = try #require(events(outputs).first)
        #expect(event.kind == .clipboard(.copy, content: "hello"))
        #expect(event.columns.modifiers == 99)
        #expect(event.context == EventContext(appName: "Notes", windowTitle: "Doc"))
        #expect(triggers(outputs) == [TriggerRequest(.clipboard, tokens: [event.token])])
    }

    @Test func clipboardContentOff() {
        var recorder = core(RecorderSettings(captureClipboardContent: false))
        let event = events(recorder.clipboard(.copy, text: "hello", focus: notes, timestamp: date(10))).first
        #expect(event?.kind == .clipboard(.copy, content: nil))
        #expect(event?.columns.textContent == nil)
    }

    @Test func clipboardRecordingOff() {
        var recorder = core(RecorderSettings(captureClipboard: false))
        #expect(recorder.clipboard(.polled, text: "x", focus: notes, timestamp: date(10)).isEmpty)
    }

    // MARK: Input demand

    @Test(arguments: [false, true], [
        (clipboard: false, content: false, demand: ClipboardDemand.off),
        (clipboard: false, content: true, demand: .off),
        (clipboard: true, content: false, demand: .eventsOnly),
        (clipboard: true, content: true, demand: .withContent),
    ])
    func inputDemandFollowsTheSettings(moves: Bool, clipboard: (clipboard: Bool, content: Bool, demand: ClipboardDemand)) {
        let settings = RecorderSettings(
            captureMouseMove: moves, captureClipboard: clipboard.clipboard, captureClipboardContent: clipboard.content)
        #expect(core(settings).inputDemand == InputDemand(mouseMoves: moves, clipboard: clipboard.demand))
    }

    @Test func inputDemandDefaults() {
        #expect(core().inputDemand == InputDemand(mouseMoves: false, clipboard: .withContent))
    }

    @Test func changingTheSettingsChangesTheDemand() {
        var recorder = core()
        recorder.settings.captureMouseMove = true
        recorder.settings.captureClipboard = false
        #expect(recorder.inputDemand == InputDemand(mouseMoves: true, clipboard: .off))
    }

    // MARK: Clicks and focus

    @Test func clickGoesThroughAttribution() throws {
        var recorder = core()
        let down = input(.mouseDown(button: 0, clickCount: 1), ms: 0, modifiers: [.command, .shift])
        #expect(recorder.input(down) == [.attributeClick(down)])

        let element = ElementContext(role: "AXButton", name: "Send")
        let outputs = recorder.click(down, appName: "Mail", windowTitle: "Inbox", element: element, browserURL: nil)
        let event = try #require(events(outputs).first)
        #expect(event.columns.button == 0)
        #expect(event.columns.modifiers == 9)
        #expect(event.columns.elementName == "Send")
        #expect(event.context == EventContext(appName: "Mail", windowTitle: "Inbox"))
        #expect(triggers(outputs) == [TriggerRequest(.click, tokens: [event.token])])
    }

    @Test func focusEvents() {
        var recorder = core()
        let switched = recorder.appSwitch(name: "Mail", pid: 30, element: nil, timestamp: date(5))
        #expect(events(switched).first?.columns.appPID == 30)
        #expect(events(switched).first?.columns.textContent == "Mail")
        #expect(triggers(switched).map(\.trigger) == [.appSwitch])

        let focused = recorder.windowFocus(app: "Mail", title: nil, element: nil, timestamp: date(6))
        #expect(events(focused).first?.columns.textContent == "Mail")
        #expect(triggers(focused).map(\.trigger) == [.windowFocus])
    }

    // MARK: Gate and sessions

    @Test func pausedRecordsNothing() {
        var recorder = core(paused: true)
        let down = input(.mouseDown(button: 0, clickCount: 1), ms: 0)
        #expect(recorder.input(down).isEmpty)
        #expect(type("abc", into: &recorder).isEmpty)
        #expect(recorder.appSwitch(name: "Mail", pid: 30, element: nil, timestamp: date(5)).isEmpty)
        #expect(recorder.clipboard(.copy, text: "x", focus: notes, timestamp: date(5)).isEmpty)
        #expect(recorder.click(down, appName: "Mail", windowTitle: "Inbox", element: nil, browserURL: nil).isEmpty)
    }

    @Test func pauseDiscardsTheOpenBurst() {
        var recorder = core()
        _ = recorder.input(key("a", ms: 0))
        _ = recorder.input(input(.scroll(deltaX: 0, deltaY: 1), ms: 0))
        #expect(recorder.setUserPaused(true, now: date(100)) == .closed)
        #expect(recorder.deadline == nil)
        #expect(recorder.flushAll().isEmpty)
    }

    @Test func resumeStartsANewSessionWithAnAppSwitchCheckpoint() {
        var recorder = core()
        let before = recorder.sessionID
        _ = recorder.setUserPaused(true, now: date(1000))
        #expect(recorder.setUserPaused(true, now: date(1500)) == nil)
        #expect(recorder.setUserPaused(false, now: date(2000)) == .opened([.trigger(TriggerRequest(.appSwitch))]))
        #expect(recorder.sessionID != before)

        let event = events(recorder.appSwitch(name: "Mail", pid: 30, element: nil, timestamp: date(2250))).first
        #expect(event?.stamp.sessionID == recorder.sessionID)
        #expect(event?.stamp.relativeMs == 250)
    }

    @Test func inputQueuedDuringPauseIsDroppedAfterResume() {
        var recorder = core()
        _ = recorder.setUserPaused(true, now: date(1000))
        _ = recorder.setUserPaused(false, now: date(2000))
        // Typed at 1.5 s while paused, delivered after the resume.
        #expect(recorder.input(key("a", ms: 1500)).isEmpty)
        #expect(recorder.clipboard(.copy, text: "x", focus: notes, timestamp: date(1500)).isEmpty)
        #expect(recorder.deadline == nil)
        _ = recorder.input(key("b", ms: 2100))
        #expect(recorder.deadline == at(2400))
    }

    @Test func systemSuspensionAndUserPauseCombine() {
        var recorder = core()
        #expect(recorder.setSystemSuspended(true, now: date(0)) == .closed)
        #expect(recorder.setUserPaused(true, now: date(1)) == nil)
        #expect(recorder.setSystemSuspended(false, now: date(2)) == nil)
        #expect(!recorder.isRecording)
        #expect(recorder.setUserPaused(false, now: date(3)) != nil)
        #expect(recorder.isRecording)
    }

    @Test func lastKeyDownIsTracked() {
        var recorder = core()
        #expect(recorder.lastKeyDownAt == nil)
        _ = recorder.input(key("s", code: 1, ms: 40, modifiers: .command))
        #expect(recorder.lastKeyDownAt == at(40))
    }

    @Test func quitFlushesTheOpenBurst() {
        var recorder = core()
        _ = recorder.input(key("a", ms: 0))
        _ = recorder.input(key("b", ms: 50))
        #expect(events(recorder.flushAll()).map(\.kind) == [.text("ab")])
    }
}
