import Testing
@testable import ObserverCore

@Suite struct ClipboardOperationTests {
    @Test func cmdCXVAreClipboardOperations() {
        #expect(ClipboardOperation(shortcutKeyCode: 8, modifiers: .command) == .copy)
        #expect(ClipboardOperation(shortcutKeyCode: 7, modifiers: .command) == .cut)
        #expect(ClipboardOperation(shortcutKeyCode: 9, modifiers: [.command, .shift]) == .paste)
    }

    @Test func otherChordsAreNotClipboardOperations() {
        #expect(ClipboardOperation(shortcutKeyCode: 8, modifiers: [.command, .control]) == nil)  // Ctrl+Cmd+C
        #expect(ClipboardOperation(shortcutKeyCode: 8, modifiers: .control) == nil)              // Ctrl+C
        #expect(ClipboardOperation(shortcutKeyCode: 8, modifiers: []) == nil)                    // plain "c"
        #expect(ClipboardOperation(shortcutKeyCode: 1, modifiers: .command) == nil)              // Cmd+S
    }

    @Test func asciiCodesAndReadDelays() {
        #expect(ClipboardOperation.allCases.map(\.asciiCode) == [99, 120, 118, 112])
        #expect(ClipboardOperation.copy.readDelay == .milliseconds(50))
        #expect(ClipboardOperation.cut.readDelay == .milliseconds(50))
        #expect(ClipboardOperation.paste.readDelay == .zero)
    }
}

@Suite struct ClipboardGateTests {
    @Test func contentFromBeforeRecordingIsNeverAdmitted() {
        // Cmd+C with nothing selected leaves the count at its startup value.
        var gate = ClipboardGate(initialChangeCount: 40)
        let admitted = [40, 39, 41].map { gate.admit(changeCount: $0) }
        #expect(admitted == [false, false, true])
    }

    /// A change passed over while clipboard was off, or in an excluded app, is never admitted
    /// later: a Cmd+C that writes nothing reads it with its old change count.
    @Test func skippedChangeIsNeverAdmitted() {
        var gate = ClipboardGate(initialChangeCount: 10)
        gate.skip(through: 11)
        let admitted = [11, 12].map { gate.admit(changeCount: $0) }
        #expect(admitted == [false, true])
    }

    @Test func skippingNeverMovesTheGateBack() {
        var gate = ClipboardGate(initialChangeCount: 20)
        gate.skip(through: 15)
        #expect([16, 21].map { gate.admit(changeCount: $0) } == [false, true])
    }

    @Test func skippingWithAnUnknownStartupCount() {
        var gate = ClipboardGate(initialChangeCount: nil)
        gate.skip(through: 5)
        #expect([5, 6].map { gate.admit(changeCount: $0) } == [false, true])
    }

    @Test func unknownStartupCountAdmitsFirstChange() {
        var gate = ClipboardGate(initialChangeCount: nil)
        #expect([40].map { gate.admit(changeCount: $0) } == [true])
    }

    /// The shortcut admits its change before privacy runs, so a copy blocked in an excluded app
    /// is not recorded later by the poll.
    @Test func sameChangeIsAdmittedOnce() {
        var gate = ClipboardGate(initialChangeCount: 39)
        // Cmd+C, then the poll sees the same change, then a new change.
        let admitted = [40, 40, 41].map { gate.admit(changeCount: $0) }
        #expect(admitted == [true, false, true])
    }

    @Test func staleChangeIsDropped() {
        var gate = ClipboardGate(initialChangeCount: nil)
        let admitted = [41, 40].map { gate.admit(changeCount: $0) }
        #expect(admitted == [true, false])
    }

    @Test func pastesAlwaysPassAndDoNotMoveTheWatermark() {
        var gate = ClipboardGate(initialChangeCount: 39)
        let admitted = [40, nil, nil, 40].map { gate.admit(changeCount: $0) }
        #expect(admitted == [true, true, true, false])
    }
}

@Suite struct MouseMoveThrottleTests {
    @Test func recordsOnlyMovesOfAtLeastFivePoints() {
        var throttle = MouseMoveThrottle()
        // 5.0 from the (0, 0) seed; then 4.9 and 5.0 from (3, 4).
        let points: [(Double, Double)] = [(3, 4), (6, 7.9), (6, 8)]
        #expect(points.map { throttle.accept(x: $0.0, y: $0.1) } == [true, false, true])
    }

    @Test func smallStepsAccumulateAgainstLastRecordedPoint() {
        var throttle = MouseMoveThrottle()
        let points: [(Double, Double)] = [(100, 100), (102, 100), (104, 100), (105, 100)]
        #expect(points.map { throttle.accept(x: $0.0, y: $0.1) } == [true, false, false, true])
    }
}
