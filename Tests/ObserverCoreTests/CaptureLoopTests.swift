import Foundation
import Testing
@testable import ObserverCore

/// The capture sequence against a fake `CaptureIO` and a manual clock.
@Suite struct CaptureLoopTests {
    let io = FakeCaptureIO()
    let clock = ManualClock()

    private func makeLoop() -> CaptureLoop<FakeCaptureIO, ManualClock> {
        CaptureLoop(io: io, typing: TypingSignal(), clock: clock)
    }

    /// Pushes `request` 2 s after the last pass, past the checkpoint floor, and runs one pass.
    private func capture(_ loop: CaptureLoop<FakeCaptureIO, ManualClock>, _ request: TriggerRequest) async {
        clock.advance(by: .seconds(2))
        await loop.push(request)
        await loop.pass()
    }

    /// Runs one pass whose capture settles first: waits for the 750 ms sleep, then passes it.
    private func captureSettling(_ loop: CaptureLoop<FakeCaptureIO, ManualClock>, _ request: TriggerRequest) async {
        clock.advance(by: .seconds(2))
        await loop.push(request)
        let pass = Task { await loop.pass() }
        #expect(await eventually { clock.hasSleeper(for: CaptureScheduler.contextCaptureSettle) })
        clock.advance(by: CaptureScheduler.contextCaptureSettle)
        await pass.value
    }

    /// Calls other than OCR, which runs or not depending on how thin the text is.
    private var calls: [FakeCaptureIO.Call] { io.calls.filter { $0 != .recognize } }

    @Test func dedupedCaptureTakesNoScreenshot() async {
        let loop = makeLoop()
        io.set { $0.canScreenshot = true }
        await captureSettling(loop, TriggerRequest(.appSwitch))
        #expect(calls == [.readWindow, .screenshot(fresh: true), .insert(jpeg: true, tokens: [])])

        io.reset()
        let click = UUID()
        await capture(loop, TriggerRequest(.click, tokens: [click]))
        // Same window text as frame 1: no screenshot, and the click links to frame 1.
        #expect(io.calls == [.readWindow, .link(tokens: [click], frameID: 1)])
    }

    @Test func appChangeSettlesBeforeItsFreshScreenshot() async {
        let loop = makeLoop()
        io.set { $0.canScreenshot = true }
        await captureSettling(loop, TriggerRequest(.appSwitch))

        io.reset()
        io.set {
            $0.pid = 43
            $0.windowText = "B"
        }
        clock.advance(by: .seconds(2))
        await loop.push(TriggerRequest(.typingPause))
        let pass = Task { await loop.pass() }
        #expect(await eventually { clock.hasSleeper(for: CaptureScheduler.contextCaptureSettle) })
        // Nothing is read before the new app has had time to draw.
        #expect(io.calls.isEmpty)
        clock.advance(by: CaptureScheduler.contextCaptureSettle)
        await pass.value
        // A typing pause in the same app would use the stream; after an app change it is fresh.
        #expect(calls == [.readWindow, .screenshot(fresh: true), .insert(jpeg: true, tokens: [])])
    }

    @Test func unknownExclusionsStoreTheFrameWithoutPixels() async {
        let loop = makeLoop()
        io.set {
            $0.canScreenshot = true
            $0.exclusionsUnknown = true
        }
        await captureSettling(loop, TriggerRequest(.appSwitch))
        #expect(io.calls == [.readWindow, .screenshot(fresh: true), .insert(jpeg: false, tokens: [])])
    }

    @Test func pauseDuringTheCaptureWritesNothing() async {
        let loop = makeLoop()
        io.set { $0.canScreenshot = true }
        await captureSettling(loop, TriggerRequest(.appSwitch))

        io.reset()
        io.set {
            // No window text, so OCR runs; recording stops while it does.
            $0.windowText = ""
            $0.pauseOnRecognize = true
        }
        let typed = UUID()
        await capture(loop, TriggerRequest(.typingPause, tokens: [typed]))
        #expect(io.calls == [.readWindow, .screenshot(fresh: false), .recognize, .link(tokens: [typed], frameID: 1)])
    }

    @Test func windowTurnedPrivateBeforeTheInsertWritesNothing() async {
        let loop = makeLoop()
        await capture(loop, TriggerRequest(.appSwitch))
        #expect(calls == [.readWindow, .insert(jpeg: false, tokens: [])])

        io.reset()
        io.set {
            $0.windowText = "B"
            $0.allowsFrame = false
        }
        let click = UUID()
        await capture(loop, TriggerRequest(.click, tokens: [click]))
        #expect(calls == [.readWindow, .link(tokens: [click], frameID: 1)])
    }

    @Test func timedOutCaptureNeverWrites() async {
        let loop = makeLoop()
        io.set {
            $0.canScreenshot = true
            $0.holdRead = true
        }
        clock.advance(by: .seconds(2))
        await loop.push(TriggerRequest(.manual))
        let pass = Task { await loop.pass() }
        // The settle and the capture's deadline both wait on the clock.
        #expect(await eventually {
            clock.hasSleeper(for: CaptureScheduler.contextCaptureSettle) && clock.hasSleeper(for: CaptureDecisions.operationTimeout)
        })
        clock.advance(by: CaptureScheduler.contextCaptureSettle)
        #expect(await eventually { io.isReadHeld })
        clock.advance(by: CaptureDecisions.operationTimeout)
        await pass.value

        // The walk returns after the loop gave up on it: the capture stops there.
        io.releaseRead()
        #expect(await !eventually(timeout: .milliseconds(200)) { io.calls.count > 1 })
        #expect(io.calls == [.readWindow])
    }

    @Test func backoffStartsAfterThreeFailures() async {
        let loop = makeLoop()
        io.set { $0.canReadWindows = false }
        await capture(loop, TriggerRequest(.manual))
        await capture(loop, TriggerRequest(.manual))
        #expect(clock.deadlines.isEmpty)

        clock.advance(by: .seconds(2))
        await loop.push(TriggerRequest(.manual))
        let pass = Task { await loop.pass() }
        // The backoff sleep is the pass's last step: it waits for the clock.
        #expect(await eventually { clock.hasSleeper(for: .seconds(1)) })
        clock.advance(by: .seconds(1))
        await pass.value
        #expect(io.calls.isEmpty)
    }
}

/// Records the calls `CaptureLoop` makes and answers from a script.
final class FakeCaptureIO: CaptureIO, @unchecked Sendable {
    enum Call: Equatable {
        case readWindow
        case screenshot(fresh: Bool)
        case recognize
        case insert(jpeg: Bool, tokens: [UUID])
        case link(tokens: [UUID], frameID: Int64)
    }

    struct Shot: CaptureShot {
        let capturedAt = Date()

        func withBGRA<R>(_ body: (BGRAFrame) throws -> R) rethrows -> R? { nil }
        func jpeg() async -> Data? { Data([0xFF, 0xD8]) }
    }

    struct Script {
        var canReadWindows = true
        var canScreenshot = false
        var isRecording = true
        var pid: Int32 = 42
        var windowText = "A"
        /// `screenshot` returns nil, as when the window exclusions are unknown.
        var exclusionsUnknown = false
        var allowsFrame = true
        /// Recording stops while OCR runs.
        var pauseOnRecognize = false
        /// `readWindow` waits for `releaseRead()`.
        var holdRead = false
    }

    private let lock = NSLock()
    private var script = Script()
    private var recorded: [Call] = []
    private var heldRead: CheckedContinuation<Void, Never>?
    private var nextFrameID: Int64 = 1

    func set(_ change: (inout Script) -> Void) { lock.withLock { change(&script) } }
    var calls: [Call] { lock.withLock { recorded } }
    func reset() { lock.withLock { recorded = [] } }
    var isReadHeld: Bool { lock.withLock { heldRead != nil } }

    func releaseRead() {
        let held = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { heldRead = nil }
            script.holdRead = false
            return heldRead
        }
        held?.resume()
    }

    private func record(_ call: Call) { lock.withLock { recorded.append(call) } }

    var canReadWindows: Bool { lock.withLock { script.canReadWindows } }
    var canScreenshot: Bool { lock.withLock { script.canScreenshot } }
    var isRecording: Bool { lock.withLock { script.isRecording } }
    var deliverySequence: UInt64? { nil }

    func focus() -> FocusSnapshot {
        FocusSnapshot(generation: 1, pid: lock.withLock { script.pid }, appName: "Notes", windowTitle: "Doc")
    }

    func readWindow(pid: Int32, appName: String) async -> WindowTextResult {
        record(.readWindow)
        if lock.withLock({ script.holdRead }) {
            await withCheckedContinuation { continuation in lock.withLock { heldRead = continuation } }
        }
        let text = lock.withLock { script.windowText }
        return .text(WindowText(appName: appName, pid: pid, windowTitle: "Doc",
                                nodes: text.isEmpty ? [] : [TextNode(role: "AXStaticText", text: text)], text: text))
    }

    func allowsFrame(_ target: PrivacyTarget) async -> Bool { lock.withLock { script.allowsFrame } }

    func display(for windowFrame: ScreenRect?) -> UInt32? { 1 }

    func screenshot(display: UInt32, fresh: Bool) async throws -> Shot? {
        record(.screenshot(fresh: fresh))
        return lock.withLock { script.exclusionsUnknown } ? nil : Shot()
    }

    func probeFrame() async throws -> Shot? { nil }

    func recognize(_ shot: Shot, window: ScreenRect?) async -> String? {
        record(.recognize)
        lock.withLock { if script.pauseOnRecognize { script.isRecording = false } }
        return nil
    }

    func insertFrame(_ record: FrameRecord, jpeg: Data?, tokens: [UUID]) async throws -> Int64 {
        self.record(.insert(jpeg: jpeg != nil, tokens: tokens))
        return lock.withLock { defer { nextFrameID += 1 }; return nextFrameID }
    }

    func link(tokens: [UUID], toFrame frameID: Int64) { record(.link(tokens: tokens, frameID: frameID)) }
    func rebuildStream() async {}
    func releaseStream() async {}
}
