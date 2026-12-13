import Testing
@testable import ObserverCore

@Suite struct InputDemandSignalTests {
    @Test func publishesTheDemand() {
        let signal = InputDemandSignal()
        signal.publish(InputDemand(mouseMoves: true, clipboard: .eventsOnly))
        #expect(signal.current == InputDemand(mouseMoves: true, clipboard: .eventsOnly))
    }

    /// The clipboard poll passes over the change pending at its first tick after each count.
    @Test func countsOnlyOffToOnClipboardSwitches() {
        let signal = InputDemandSignal(InputDemand(clipboard: .withContent))
        #expect(signal.clipboardState.resumes == 0)
        signal.publish(InputDemand(clipboard: .eventsOnly))
        signal.publish(InputDemand(mouseMoves: true, clipboard: .eventsOnly))
        #expect(signal.clipboardState.resumes == 0)

        signal.publish(InputDemand(clipboard: .off))
        signal.publish(InputDemand(clipboard: .off))
        #expect(signal.clipboardState.resumes == 0)
        signal.publish(InputDemand(clipboard: .withContent))
        #expect(signal.clipboardState == (.withContent, 1))

        signal.publish(InputDemand(clipboard: .off))
        signal.publish(InputDemand(clipboard: .eventsOnly))
        #expect(signal.clipboardState.resumes == 2)
    }
}
