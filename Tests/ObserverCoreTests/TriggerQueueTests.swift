import Foundation
import Testing
@testable import ObserverCore

@Suite struct TriggerQueueTests {
    @Test func emptyDrainsToNil() {
        var queue = TriggerQueue()
        #expect(queue.isEmpty)
        #expect(queue.drain() == nil)
    }

    @Test func drainMergesEverythingAndEmpties() {
        var queue = TriggerQueue()
        let a = UUID(), b = UUID()
        queue.push(TriggerRequest(.clipboard, tokens: [a]))
        queue.push(TriggerRequest(.click, tokens: [b]))
        #expect(!queue.isEmpty)
        #expect(queue.drain() == TriggerRequest(.clipboard, tokens: [a, b]))
        #expect(queue.isEmpty)
        #expect(queue.drain() == nil)
    }

    @Test func overflowDropsTheOldest() {
        var queue = TriggerQueue()
        let tokens = (0...TriggerQueue.capacity).map { _ in UUID() }
        for token in tokens {
            queue.push(TriggerRequest(.click, tokens: [token]))
        }
        #expect(queue.drain() == TriggerRequest(.click, tokens: Array(tokens.dropFirst())))
    }
}
