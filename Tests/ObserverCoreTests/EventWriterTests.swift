import Foundation
import GRDB
import Testing
@testable import ObserverCore

@Suite struct EventWriterTests {
    let temp: TempDirectory
    let database: AppDatabase
    let timer = ManualTimer()

    init() throws {
        temp = try TempDirectory()
        database = try AppDatabase(path: temp.databasePath)
    }

    private func writer() -> EventWriter {
        EventWriter(database: database, snapshots: temp.snapshots, sleep: timer.sleep)
    }

    private func eventCount() throws -> Int {
        try database.int("SELECT COUNT(*) FROM ui_events")
    }

    private func frameID(ofEventAt relativeMs: Int64) throws -> Int64? {
        try database.read { try Int64.fetchOne($0, sql: "SELECT frame_id FROM ui_events WHERE relative_ms = ?", arguments: [relativeMs]) }
    }

    private func frame(app: String? = "Notes", window: String? = "Doc", url: String? = nil, text: String? = "body") -> FrameRecord {
        FrameRecord(
            timestamp: Date(timeIntervalSince1970: 1_796_464_800.5), displayID: 2, appName: app, windowName: window,
            browserURL: url, accessibilityText: text, fullText: text, textSource: .accessibility,
            captureTrigger: .click, contentHash: ContentHash.of(text ?? "")
        )
    }

    /// Makes every insert into `table` fail until the returned trigger name is dropped.
    private func failInserts(into table: String) throws -> String {
        let name = "test_fail_\(table)"
        try database.execute("CREATE TRIGGER \(name) BEFORE INSERT ON \(table) BEGIN SELECT RAISE(ABORT, 'forced failure'); END")
        return name
    }

    // MARK: Batching (5.3)

    @Test func flushesAtOneHundredEvents() async throws {
        let writer = writer()
        for ms in 0..<99 {
            await writer.append(textEvent(at: Int64(ms)))
        }
        #expect(try eventCount() == 0)
        await writer.append(textEvent(at: 99))
        #expect(try eventCount() == 100)
        #expect(await writer.pendingCount == 0)
    }

    @Test func flushesOneSecondAfterTheOldestEvent() async throws {
        let writer = writer()
        await writer.append(textEvent(at: 0))
        await writer.append(textEvent(at: 10))
        #expect(await eventually { timer.armed })
        #expect(try eventCount() == 0)
        timer.fire()
        #expect(try await eventually { try eventCount() == 2 })
        #expect(await writer.pendingCount == 0)
    }

    @Test func shutdownFlushesPendingEvents() async throws {
        let writer = writer()
        await writer.append(textEvent(at: 0))
        await writer.append(textEvent(at: 1))
        #expect(await writer.shutdown())
        #expect(try eventCount() == 2)
    }

    @Test func failedBatchIsKeptAndRetriedOnce() async throws {
        let writer = writer()
        let trigger = try failInserts(into: "ui_events")
        await writer.append(textEvent(at: 0))
        await writer.append(textEvent(at: 1))
        #expect(await writer.flush() == false)
        #expect(await writer.pendingCount == 2)
        #expect(try eventCount() == 0)

        try database.execute("DROP TRIGGER \(trigger)")
        #expect(await eventually { timer.armed })
        timer.fire()
        #expect(try await eventually { try eventCount() == 2 })
        #expect(await writer.pendingCount == 0)
        #expect(await writer.flush())
        #expect(try eventCount() == 2)
    }

    @Test func failingWriterKeepsAtMostOneThousandNewestEvents() async throws {
        let writer = writer()
        let trigger = try failInserts(into: "ui_events")
        let dropped = 5
        for ms in 0..<(EventWriter.maxPending + dropped) {
            await writer.append(textEvent(at: Int64(ms)))
        }
        #expect(await writer.pendingCount == EventWriter.maxPending)
        try database.execute("DROP TRIGGER \(trigger)")
        #expect(await writer.shutdown())
        #expect(try eventCount() == EventWriter.maxPending)
        #expect(try database.int("SELECT MIN(relative_ms) FROM ui_events") == dropped)
    }

    @Test func storesUIEventColumns() async throws {
        let writer = writer()
        let element = ElementContext(role: "AXButton", name: "Send", bounds: ElementBounds(x: 10, y: 30, width: 100, height: 20))
        let click = UIEvent.click(
            x: 15, y: 35, button: 0, clickCount: 1, modifiers: [.command], appName: "Mail", windowTitle: "Inbox",
            browserURL: nil, element: element, stamp: stamp(42)
        )
        await writer.append(click)
        await writer.append(textEvent("héllo", at: 43))
        await writer.shutdown()

        let row = try #require(try database.row("SELECT * FROM ui_events WHERE event_type = 'click'"))
        #expect(row["timestamp"] as String == "2027-01-15T08:00:00.042Z")
        #expect(row["session_id"] as String == testSession.uuidString.lowercased())
        #expect(row["relative_ms"] as Int64 == 42)
        #expect(row["x"] as Int == 15)
        #expect(row["modifiers"] as Int == 8)
        #expect(row["app_name"] as String == "Mail")
        #expect(row["window_title"] as String == "Inbox")
        #expect(row["element_role"] as String == "AXButton")
        #expect(row["element_name"] as String == "Send")
        let bounds = try JSONDecoder().decode(ElementBounds.self, from: Data((row["element_bounds"] as String).utf8))
        #expect(bounds == ElementBounds(x: 10, y: 30, width: 100, height: 20))
        #expect(row["frame_id"] as Int64? == nil)
        #expect(row["text_content"] as String? == nil)

        let text = try #require(try database.row("SELECT * FROM ui_events WHERE event_type = 'text'"))
        #expect(text["text_content"] as String == "héllo")
        #expect(text["text_length"] as Int == 6)
    }

    // MARK: Frames (5.4)

    @Test func insertFrameStoresTheRowAndSnapshot() async throws {
        let writer = writer()
        let id = try await writer.insertFrame(frame(), jpeg: Data([0xFF, 0xD8, 0xFF]))
        let row = try #require(try database.row("SELECT * FROM frames WHERE id = ?", [id]))
        #expect(row["device_name"] as String == "monitor_2")
        #expect(row["capture_trigger"] as String == "click")
        #expect(row["text_source"] as String == "accessibility")
        #expect(row["timestamp"] as String == "2026-12-05T10:00:00.500Z")
        #expect(row["focused"] as Bool == true)
        #expect(row["content_hash"] as Int64 == ContentHash.of("body"))
        let path = try #require(row["snapshot_path"] as String?)
        #expect(path == temp.snapshots.url(timestamp: Date(timeIntervalSince1970: 1_796_464_800.5), displayID: 2).path)
        #expect(path.hasSuffix("snapshots/2026-12-05/1796464800500_m2.jpg"))
        #expect(FileManager.default.contents(atPath: path) == Data([0xFF, 0xD8, 0xFF]))
    }

    @Test func frameWithoutImageHasNoSnapshotPath() async throws {
        let id = try await writer().insertFrame(frame())
        #expect(try database.read { try String.fetchOne($0, sql: "SELECT snapshot_path FROM frames WHERE id = ?", arguments: [id]) } == nil)
    }

    @Test func insertFrameFlushesAndLinksItsTriggerEvents() async throws {
        let writer = writer()
        let typed = textEvent(at: 1)
        let other = textEvent(at: 2)
        await writer.append(typed)
        await writer.append(other)
        let id = try await writer.insertFrame(frame(), tokens: [typed.token, UUID()])
        #expect(try eventCount() == 2)
        #expect(try frameID(ofEventAt: 1) == id)
        #expect(try frameID(ofEventAt: 2) == nil)
    }

    @Test func linkingRequiresTheSameAppWindowAndURL() async throws {
        let writer = writer()
        let otherWindow = textEvent(window: "Other", at: 1)
        let otherApp = textEvent(app: "Mail", at: 2)
        let noTitle = UIEvent.appSwitch(name: "Notes", pid: 42, stamp: stamp(3))
        let sameURL = UIEvent.click(
            x: 0, y: 0, button: 0, clickCount: 1, modifiers: [], appName: "Safari", windowTitle: "Docs",
            browserURL: "https://a.example", element: nil, stamp: stamp(4)
        )
        let otherURL = UIEvent.click(
            x: 0, y: 0, button: 0, clickCount: 1, modifiers: [], appName: "Safari", windowTitle: "Docs",
            browserURL: "https://b.example", element: nil, stamp: stamp(5)
        )
        for event in [otherWindow, otherApp, noTitle, sameURL, otherURL] {
            await writer.append(event)
        }
        let notes = try await writer.insertFrame(frame(), tokens: [otherWindow.token, otherApp.token, noTitle.token])
        let safari = try await writer.insertFrame(
            frame(app: "Safari", window: "Docs", url: "https://a.example"), tokens: [sameURL.token, otherURL.token]
        )
        #expect(notes != safari)
        #expect(try frameID(ofEventAt: 1) == nil)
        #expect(try frameID(ofEventAt: 2) == nil)
        #expect(try frameID(ofEventAt: 3) == nil)
        #expect(try frameID(ofEventAt: 4) == safari)
        #expect(try frameID(ofEventAt: 5) == nil)
    }

    @Test func linkedEventsKeepTheirFirstFrame() async throws {
        let writer = writer()
        let typed = textEvent(at: 1)
        await writer.append(typed)
        let first = try await writer.insertFrame(frame(), tokens: [typed.token])
        _ = try await writer.insertFrame(frame(), tokens: [typed.token])
        try await writer.link(tokens: [typed.token], toFrame: first + 1)
        #expect(try frameID(ofEventAt: 1) == first)
    }

    @Test func debouncedTokensLinkToAnEarlierFrame() async throws {
        let writer = writer()
        let id = try await writer.insertFrame(frame())
        let typed = textEvent(at: 1)
        await writer.append(typed)
        try await writer.link(tokens: [typed.token], toFrame: id)
        #expect(try frameID(ofEventAt: 1) == id)
    }

    @Test func failedFrameInsertDeletesTheSnapshot() async throws {
        let writer = writer()
        _ = try failInserts(into: "frames")
        let record = frame()
        await #expect(throws: DatabaseError.self) {
            try await writer.insertFrame(record, jpeg: Data([0xFF, 0xD8]))
        }
        let url = temp.snapshots.url(timestamp: record.timestamp, displayID: record.displayID)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try database.int("SELECT COUNT(*) FROM frames") == 0)
    }

    // MARK: Token map

    @Test func tokenMapEvictsTheOldest() {
        var map = TokenRowMap(capacity: 3)
        let tokens = (0..<5).map { _ in UUID() }
        for (index, token) in tokens.enumerated() {
            map.insert(token, rowID: Int64(index))
        }
        #expect(map.count == 3)
        #expect(map[tokens[0]] == nil)
        #expect(map[tokens[1]] == nil)
        #expect(map[tokens[2]] == 2)
        #expect(map[tokens[4]] == 4)
        for index in 5..<20 {
            map.insert(UUID(), rowID: Int64(index))
        }
        #expect(map.count == 3)
        #expect(map[tokens[4]] == nil)
    }
}

@Suite struct SnapshotStoreTests {
    @Test func pathIsUTCDayThenEpochMillisAndDisplay() throws {
        let temp = try TempDirectory()
        let store = temp.snapshots
        // 2026-12-10T20:00:00.250Z: Dec 11 01:30 in UTC+5:30, still the Dec 10 folder.
        let date = Date(timeIntervalSince1970: 1_796_932_800.25)
        let url = try store.write(jpeg: Data([1, 2, 3]), timestamp: date, displayID: 69_733_632)
        #expect(url == store.root.appendingPathComponent("2026-12-10/1796932800250_m69733632.jpg"))
        #expect(FileManager.default.contents(atPath: url.path) == Data([1, 2, 3]))
        store.remove(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        store.remove(url)  // already gone: no error
    }
}
