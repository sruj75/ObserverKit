import Foundation
import Testing
@testable import ObserverCore

@Suite struct DBTimestampTests {
    /// 2026-12-05T10:00:00Z.
    let base = Date(timeIntervalSince1970: 1_796_464_800)

    @Test func formatIsISO8601UTCWithMilliseconds() {
        #expect(DBTimestamp.string(base.addingTimeInterval(0.123)) == "2026-12-05T10:00:00.123Z")
        #expect(DBTimestamp.string(base) == "2026-12-05T10:00:00.000Z")
        #expect(DBTimestamp.string(Date(timeIntervalSince1970: 0)) == "1970-01-01T00:00:00.000Z")
    }

    @Test func millisecondsAreTruncatedNotRounded() {
        #expect(DBTimestamp.string(base.addingTimeInterval(59.9996)) == "2026-12-05T10:00:59.999Z")
        #expect(DBTimestamp.string(base.addingTimeInterval(-0.0004)) == "2026-12-05T09:59:59.999Z")
    }

    @Test func doubleNoiseDoesNotLoseAMillisecond() {
        for ms in [1, 7, 123, 457, 999] {
            let date = Date(timeIntervalSince1970: 1_800_000_000 + Double(ms) / 1000)
            #expect(DBTimestamp.string(date).hasSuffix(String(format: ".%03dZ", ms)))
            #expect(DBTimestamp.epochMilliseconds(date) == 1_800_000_000_000 + Int64(ms))
        }
    }

    @Test func lexicalOrderIsTimeOrder() {
        let offsets: [TimeInterval] = [-86_400, -1, -0.001, 0, 0.001, 0.009, 0.01, 0.999, 1, 59.999, 60, 3_600, 86_399.999, 86_400, 31_536_000]
        let dates = offsets.map { base.addingTimeInterval($0) }
        let strings = dates.map(DBTimestamp.string)
        #expect(strings == strings.sorted())
        #expect(Set(strings).count == strings.count)
    }

    @Test func utcDayIgnoresTheLocalTimeZone() {
        // 2026-12-10T20:00Z is already Dec 11 (01:30) in UTC+5:30.
        let date = Date(timeIntervalSince1970: 1_796_932_800)
        #expect(DBTimestamp.utcDay(date) == "2026-12-10")
        #expect(DBTimestamp.utcDay(date.addingTimeInterval(4 * 3600 - 0.001)) == "2026-12-10")
        #expect(DBTimestamp.utcDay(date.addingTimeInterval(4 * 3600)) == "2026-12-11")
    }
}
