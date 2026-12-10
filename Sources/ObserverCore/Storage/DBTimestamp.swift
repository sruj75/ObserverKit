import Foundation

/// Timestamp text stored in `frames.timestamp` and `ui_events.timestamp`.
///
/// ISO-8601 in UTC with milliseconds (`2026-12-05T10:00:00.123Z`). Screenpipe stores RFC 3339 text
/// (`to_rfc3339()`: `+00:00` and a variable number of fraction digits); a fixed width with `Z` sorts
/// lexically in time order, so range queries can compare strings. Milliseconds are truncated, never
/// rounded up into the next second.
public enum DBTimestamp {
    public static func string(_ date: Date) -> String {
        let (seconds, millis) = split(date)
        let t = utc(seconds)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
            t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec, millis
        )
    }

    /// The UTC calendar day (`YYYY-MM-DD`): the snapshot folder name, as screenpipe's
    /// `snapshot_writer` names folders from the UTC capture time.
    public static func utcDay(_ date: Date) -> String {
        let t = utc(split(date).seconds)
        return String(format: "%04d-%02d-%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday)
    }

    /// Milliseconds since 1970, truncated. The time is first rounded to whole microseconds so a
    /// value such as `.123` that `Double` holds as `.12299999…` still gives 123.
    public static func epochMilliseconds(_ date: Date) -> Int64 {
        let micros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        return micros >= 0 ? micros / 1000 : (micros - 999) / 1000
    }

    private static func split(_ date: Date) -> (seconds: Int64, millis: Int32) {
        let ms = epochMilliseconds(date)
        let seconds = ms >= 0 ? ms / 1000 : (ms - 999) / 1000
        return (seconds, Int32(ms - seconds * 1000))
    }

    private static func utc(_ seconds: Int64) -> tm {
        var time = time_t(seconds)
        var parts = tm()
        gmtime_r(&time, &parts)
        return parts
    }
}
