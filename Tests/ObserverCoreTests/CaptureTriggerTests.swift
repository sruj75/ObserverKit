import Foundation
import Testing
@testable import ObserverCore

@Suite struct CaptureTriggerTests {
    /// Port of screenpipe's `test_capture_trigger_as_str`.
    @Test func storedNamesMatchScreenpipe() {
        let expected: [CaptureTrigger: String] = [
            .appSwitch: "app_switch",
            .windowFocus: "window_focus",
            .click: "click",
            .typingPause: "typing_pause",
            .scrollStop: "scroll_stop",
            .keyPress: "key_press",
            .clipboard: "clipboard",
            .visualChange: "visual_change",
            .idle: "idle",
            .manual: "manual",
        ]
        #expect(expected.count == CaptureTrigger.allCases.count)
        for trigger in CaptureTrigger.allCases {
            #expect(trigger.rawValue == expected[trigger])
        }
    }

    /// Port of screenpipe's `hard_vs_soft_checkpoint_trigger_split`.
    @Test func hardAndSoftCheckpointSplit() {
        let hard = CaptureTrigger.allCases.filter(\.isHardCheckpoint)
        let soft = CaptureTrigger.allCases.filter(\.isSoftCheckpoint)
        #expect(Set(hard) == [.appSwitch, .windowFocus, .scrollStop, .idle, .manual])
        #expect(Set(soft) == [.typingPause, .keyPress, .clipboard])
        #expect(!CaptureTrigger.click.isCheckpoint)
        #expect(!CaptureTrigger.visualChange.isCheckpoint)
        #expect(CaptureTrigger.allCases.filter(\.isCheckpoint).count == 8)
    }

    // MARK: merge (ports of screenpipe's `reduce_drained_*` tests)

    private let ids = (0..<4).map { _ in UUID() }

    @Test func latestCheckpointWinsAndTokensAccumulate() {
        let merged = TriggerRequest.merge([
            TriggerRequest(.click, tokens: [ids[0]]),
            TriggerRequest(.appSwitch, tokens: [ids[1]]),
            TriggerRequest(.windowFocus, tokens: [ids[2]]),
        ])
        #expect(merged == TriggerRequest(.windowFocus, tokens: [ids[0], ids[1], ids[2]]))
    }

    @Test func checkpointSurvivesTrailingClick() {
        let merged = TriggerRequest.merge([
            TriggerRequest(.clipboard, tokens: [ids[0]]),
            TriggerRequest(.click, tokens: [ids[1]]),
        ])
        #expect(merged == TriggerRequest(.clipboard, tokens: [ids[0], ids[1]]))
    }

    @Test func latestCheckpointWinsAmongCheckpoints() {
        let merged = TriggerRequest.merge([
            TriggerRequest(.clipboard, tokens: [ids[0]]),
            TriggerRequest(.windowFocus, tokens: [ids[1]]),
            TriggerRequest(.keyPress, tokens: [ids[2]]),
        ])
        #expect(merged == TriggerRequest(.keyPress, tokens: [ids[0], ids[1], ids[2]]))
    }

    @Test func scrollStopKeepsAllItsTokens() {
        let merged = TriggerRequest.merge([TriggerRequest(.scrollStop, tokens: ids)])
        #expect(merged == TriggerRequest(.scrollStop, tokens: ids))
    }

    @Test func clicksOnlyKeepTheLatest() {
        let merged = TriggerRequest.merge([
            TriggerRequest(.click, tokens: [ids[0]]),
            TriggerRequest(.click, tokens: [ids[1]]),
        ])
        #expect(merged == TriggerRequest(.click, tokens: [ids[0], ids[1]]))
    }

    @Test func checkpointSurvivesTrailingVisualChange() {
        let merged = TriggerRequest.merge([
            TriggerRequest(.windowFocus, tokens: [ids[0]]),
            TriggerRequest(.visualChange),
        ])
        #expect(merged == TriggerRequest(.windowFocus, tokens: [ids[0]]))
    }

    @Test func emptyBatchIsNil() {
        #expect(TriggerRequest.merge([]) == nil)
    }
}
