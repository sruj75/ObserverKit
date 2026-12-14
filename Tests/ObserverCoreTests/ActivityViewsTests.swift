import Foundation
import GRDB
import Testing
@testable import ObserverCore

/// The values readers see through the public views, for rows written the way the observer writes
/// them: through `EventWriter`.
@Suite struct ActivityViewsTests {
    let temp: TempDirectory
    let database: AppDatabase
    let writer: EventWriter

    init() throws {
        temp = try TempDirectory()
        database = try AppDatabase(path: temp.databasePath)
        writer = EventWriter(database: database, snapshots: temp.snapshots, sleep: ManualTimer().sleep)
    }

    /// Appends `events` and writes them at once.
    private func store(_ events: UIEvent...) async {
        for event in events {
            await writer.append(event)
        }
        await writer.flush()
    }

    private func events() throws -> [Row] {
        try database.pool.read { try Row.fetchAll($0, sql: "SELECT * FROM activity_events ORDER BY id") }
    }

    private func frameRow(_ id: Int64) throws -> Row? {
        try database.row("SELECT * FROM activity_frames WHERE id = ?", [id])
    }

    /// A frame of Notes / Doc whose `full_text` is `text` as given, empty string included.
    private func frame(text: String? = "body", at seconds: TimeInterval = 1_800_000_000.5) -> FrameRecord {
        FrameRecord(
            timestamp: Date(timeIntervalSince1970: seconds), displayID: 2, appName: "Notes", windowName: "Doc",
            accessibilityText: text, fullText: text, textSource: text == nil ? nil : .accessibility,
            captureTrigger: .click
        )
    }

    private func click(button: Int = 0, at relativeMs: Int64 = 0) -> UIEvent {
        .click(
            x: 10, y: 20, button: button, clickCount: 1, modifiers: [.command, .shift],
            appName: "Notes", windowTitle: "Doc", element: nil, stamp: stamp(relativeMs)
        )
    }

    // MARK: Events

    @Test func everyKindWithTextOnlyForTextAndClipboard() async throws {
        await store(
            click(),
            UIEvent(stamp: stamp(1), context: context(), kind: .move(x: 1, y: 2)),
            UIEvent(stamp: stamp(2), context: context(), kind: .scroll(x: 1, y: 2, deltaX: 3, deltaY: -4)),
            UIEvent(stamp: stamp(3), context: context(), kind: .key(keyCode: 53, modifiers: [])),
            textEvent("hello", at: 4),
            .appSwitch(name: "Safari", pid: 42, stamp: stamp(5)),
            .windowFocus(app: "Safari", title: "Inbox", stamp: stamp(6)),
            .clipboard(.copy, content: "copied", context: context(), stamp: stamp(7))
        )
        let rows = try events()
        #expect(rows.map { $0["kind"] as String } == EventType.allCases.map(\.rawValue))
        #expect(rows.map { $0["text"] as String? } == [nil, nil, nil, nil, "hello", nil, nil, "copied"])

        let appSwitch = rows[5]
        #expect(appSwitch["app_name"] as String? == "Safari")
        let scroll = rows[2]
        #expect(scroll["scroll_dx"] as Int? == 3 && scroll["scroll_dy"] as Int? == -4)
        #expect(rows[0]["scroll_dx"] as Int? == nil && rows[0]["scroll_dy"] as Int? == nil)
        #expect(rows.allSatisfy { $0["recording_session_id"] as String? == testSession.uuidString.lowercased() })
    }

    @Test func clipboardActionsAndContentOff() async throws {
        await store(
            .clipboard(.copy, content: "a", context: context(), stamp: stamp(0)),
            .clipboard(.cut, content: "b", context: context(), stamp: stamp(1)),
            .clipboard(.paste, content: "c", context: context(), stamp: stamp(2)),
            .clipboard(.polled, content: "d", context: context(), stamp: stamp(3)),
            .clipboard(.copy, content: nil, context: context(), stamp: stamp(4))
        )
        let rows = try events()
        #expect(rows.map { $0["clipboard_action"] as String? } == ["copy", "cut", "paste", "changed", "copy"])
        #expect(rows.map { $0["text"] as String? } == ["a", "b", "c", "d", nil])
    }

    @Test func mouseButtonsAreNamed() async throws {
        await store(click(button: 0), click(button: 1, at: 1), textEvent(at: 2))
        #expect(try events().map { $0["mouse_button"] as String? } == ["left", "right", nil])
    }

    @Test func modifiersOnlyOnClicksAndKeys() async throws {
        await store(
            click(),
            UIEvent(stamp: stamp(1), context: context(), kind: .key(keyCode: 0, modifiers: [.command])),
            .clipboard(.paste, content: "x", context: context(), stamp: stamp(2))
        )
        #expect(try events().map { $0["modifiers"] as Int? } == [9, 8, nil])
    }

    @Test func timestampsAreUTCWithMilliseconds() async throws {
        await store(click(at: 123))
        let frameID = try await writer.insertFrame(frame(at: 1_800_000_000.456))
        let occurredAt: String = try #require(try events().first?["occurred_at"])
        let capturedAt: String = try #require(try frameRow(frameID)?["captured_at"])
        #expect(occurredAt == "2027-01-15T08:00:00.123Z")
        #expect(capturedAt == "2027-01-15T08:00:00.456Z")
    }

    @Test func eventsKeepWriteOrderWhenStampedEarlier() async throws {
        await store(click(at: 2000), click(at: 3000))
        // A typing burst completes after later events and carries its first keystroke's time.
        await store(textEvent("burst", at: 1000))
        let rows = try events()
        #expect(rows.map { $0["text"] as String? } == [nil, nil, "burst"])
        let ids = rows.map { $0["id"] as Int64 }
        #expect(ids == ids.sorted())
        #expect((rows[2]["occurred_at"] as String) < (rows[0]["occurred_at"] as String))
    }

    // MARK: Frames

    @Test func screenshotPathIsAbsoluteOrNull() async throws {
        let record = frame()
        let withShot = try await writer.insertFrame(record, jpeg: Data([0xFF, 0xD8, 0xFF]))
        let without = try await writer.insertFrame(frame())
        let path: String = try #require(try frameRow(withShot)?["screenshot_path"])
        #expect(path.hasPrefix("/"))
        #expect(path == temp.snapshots.url(timestamp: record.timestamp, displayID: record.displayID).path)
        #expect(try frameRow(without)?["screenshot_path"] as String? == nil)
    }

    @Test func frameFieldsAreRenamed() async throws {
        let id = try await writer.insertFrame(frame(text: "hello"))
        let row = try #require(try frameRow(id))
        #expect(row["window_title"] as String? == "Doc")
        #expect(row["screen_text"] as String? == "hello")
        #expect(row["text_source"] as String? == "accessibility")
        #expect(row["trigger"] as String? == "click")
    }

    @Test func frameIDIsFilledInOnceAndThenKept() async throws {
        let event = click()
        await store(event)
        #expect(try events().first?["frame_id"] as Int64? == nil)

        let first = try await writer.insertFrame(frame(), tokens: [event.token])
        #expect(try events().first?["frame_id"] as Int64? == first)

        _ = try await writer.insertFrame(frame(), tokens: [event.token])
        #expect(try events().first?["frame_id"] as Int64? == first)
    }

    // MARK: Search

    private static let searchQuery = """
        SELECT f.id FROM activity_frame_search s JOIN activity_frames f ON f.id = s.frame_id
        WHERE s.screen_text MATCH ? ORDER BY s.rank
        """

    @Test func searchRanksBestMatchFirst() async throws {
        let weak = try await writer.insertFrame(frame(text: "claude once among many other unrelated words on this screen"))
        let strong = try await writer.insertFrame(frame(text: "claude claude claude"))
        _ = try await writer.insertFrame(frame(text: "nothing relevant"))
        let ids = try database.read { try Int64.fetchAll($0, sql: Self.searchQuery, arguments: ["claude"]) }
        #expect(ids == [strong, weak])
    }

    @Test func searchUsesTheFullTextIndex() throws {
        let plan = try database.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + Self.searchQuery, arguments: ["claude"])
                .map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("VIRTUAL TABLE INDEX") && $0.contains(":M") }, "\(plan)")
    }

    @Test func framesWithoutTextAreNotSearchable() async throws {
        let empty = try await writer.insertFrame(frame(text: ""))
        let none = try await writer.insertFrame(frame(text: nil))
        _ = try await writer.insertFrame(frame(text: "body"))
        #expect(try database.int("SELECT COUNT(*) FROM activity_frame_search") == 1)
        let searchable = try database.read { try Int64.fetchAll($0, sql: "SELECT frame_id FROM activity_frame_search") }
        #expect(!searchable.contains(empty) && !searchable.contains(none))
        #expect(try frameRow(empty)?["screen_text"] as String? == nil)
        #expect(try frameRow(none)?["screen_text"] as String? == nil)
    }
}
