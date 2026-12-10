import Foundation
import GRDB
import Testing
@testable import ObserverCore

@Suite struct AppDatabaseTests {
    let temp: TempDirectory
    let database: AppDatabase

    init() throws {
        temp = try TempDirectory()
        database = try AppDatabase(path: temp.databasePath)
    }

    static let frameColumns = [
        "id", "timestamp", "device_name", "app_name", "window_name", "browser_url", "focused",
        "snapshot_path", "accessibility_text", "full_text", "text_source", "capture_trigger", "content_hash",
    ]
    static let uiEventColumns = [
        "id", "timestamp", "session_id", "relative_ms", "event_type", "x", "y", "delta_x", "delta_y",
        "button", "click_count", "key_code", "modifiers", "text_content", "text_length", "app_name",
        "app_pid", "window_title", "browser_url", "element_role", "element_name", "element_value",
        "element_description", "element_bounds", "element_ancestors", "frame_id",
    ]

    private func columns(_ table: String, in database: AppDatabase) throws -> [String] {
        try database.read { db in
            try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))").map { $0["name"] as String }
        }
    }

    private func indexes(_ table: String, in database: AppDatabase) throws -> [String: [String]] {
        try database.read { db in
            let names = try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = ? AND sql IS NOT NULL", arguments: [table])
            return try Dictionary(uniqueKeysWithValues: names.map { name in
                (name, try Row.fetchAll(db, sql: "PRAGMA index_info(\(name))").map { $0["name"] as String })
            })
        }
    }

    @Test func createsTheDatabaseAndItsFolder() throws {
        let directory = temp.url.appendingPathComponent("NeuroprodObserver", isDirectory: true)
        _ = try AppDatabase.open(in: directory)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("db.sqlite").path))
    }

    @Test func reopeningKeepsRowsAndRunsNoMigrationTwice() throws {
        let temp = try TempDirectory()  // its own file, first opened here
        do {
            let database = try AppDatabase(path: temp.databasePath)
            try database.execute("INSERT INTO ui_events (timestamp, event_type) VALUES ('2026-12-05T10:00:00.000Z', 'click')")
        }
        let database = try AppDatabase(path: temp.databasePath)
        #expect(try database.int("SELECT COUNT(*) FROM ui_events") == 1)
        let applied = try database.read { try AppDatabase.migrator.appliedIdentifiers($0) }
        #expect(applied == ["v1_frames", "v1_ui_events"])
        #expect(try database.int("SELECT COUNT(*) FROM grdb_migrations") == 2)
    }

    @Test func tablesHaveTheSpecColumns() throws {
        #expect(try columns("frames", in: database) == Self.frameColumns)
        #expect(try columns("ui_events", in: database) == Self.uiEventColumns)
    }

    @Test func tablesHaveTheSpecIndexes() throws {
        #expect(try indexes("frames", in: database) == [
            "idx_frames_timestamp": ["timestamp"],
            "idx_frames_app_name_timestamp": ["app_name", "timestamp"],
            "idx_frames_timestamp_device": ["timestamp", "device_name"],
        ])
        #expect(try indexes("ui_events", in: database) == [
            "idx_ui_events_timestamp": ["timestamp"],
            "idx_ui_events_event_type": ["event_type"],
            "idx_ui_events_app_name": ["app_name"],
            "idx_ui_events_session_id": ["session_id"],
            "idx_ui_events_frame_id": ["frame_id"],
        ])
    }

    @Test func eventTypeQueriesUseTheIndex() throws {
        let plan = try database.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT * FROM ui_events WHERE event_type = 'click'")
                .map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("idx_ui_events_event_type") })
    }

    @Test func usesWriteAheadLoggingAndABusyTimeout() throws {
        #expect(try database.read { try String.fetchOne($0, sql: "PRAGMA journal_mode") } == "wal")
        #expect(try database.int("PRAGMA busy_timeout") == 5000)
        #expect(try database.pool.write { try Int.fetchOne($0, sql: "PRAGMA busy_timeout") } == 5000)
    }

    @Test func todayCountsStartAtLocalMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 5 * 3600 + 1800)!  // UTC+5:30
        // Local midnight of Dec 11 is 2026-12-10T18:30:00Z.
        let now = Date(timeIntervalSince1970: 1_796_932_800)  // 2026-12-10T20:00Z, Dec 11 01:30 local
        try database.execute("""
            INSERT INTO ui_events (timestamp, event_type) VALUES
                ('2026-12-10T18:29:59.999Z', 'click'), ('2026-12-10T18:30:00.000Z', 'click'), ('2026-12-10T19:00:00.000Z', 'text');
            INSERT INTO frames (timestamp, capture_trigger) VALUES
                ('2026-12-10T10:00:00.000Z', 'idle'), ('2026-12-10T19:59:00.000Z', 'click');
            """)
        #expect(try database.todayCounts(now: now, calendar: calendar) == ActivityCounts(frames: 1, events: 2))
    }

    @Test func anotherConnectionReadsWhileTheAppHoldsTheDatabase() throws {
        try database.execute("INSERT INTO ui_events (timestamp, event_type) VALUES ('2026-12-05T10:00:00.000Z', 'click')")
        let reader = try DatabaseQueue(path: temp.databasePath, configuration: { var c = Configuration(); c.readonly = true; return c }())
        #expect(try reader.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM ui_events") } == 1)
    }
}

@Suite struct FrameFTSTests {
    let temp: TempDirectory
    let database: AppDatabase

    init() throws {
        temp = try TempDirectory()
        database = try AppDatabase(path: temp.databasePath)
    }

    private func insertFrame(_ database: AppDatabase, text: String?, app: String = "Notes") throws -> Int64 {
        try database.pool.write { db in
            try db.execute(
                sql: "INSERT INTO frames (timestamp, app_name, window_name, full_text) VALUES ('2026-12-05T10:00:00.000Z', ?, 'Doc', ?)",
                arguments: [app, text]
            )
            return db.lastInsertedRowID
        }
    }

    private func matches(_ query: String, in database: AppDatabase) throws -> [Int64] {
        try database.read { db in
            try Int64.fetchAll(db, sql: "SELECT rowid FROM frames_fts WHERE frames_fts MATCH ? ORDER BY rowid", arguments: [query])
        }
    }

    private func indexedRows(_ database: AppDatabase) throws -> Int {
        // The FTS5 docsize shadow table has one row per indexed document.
        try database.int("SELECT COUNT(*) FROM frames_fts_docsize")
    }

    @Test func insertIndexesOnlyNonEmptyText() throws {
        let indexed = try insertFrame(database, text: "quarterly budget review")
        _ = try insertFrame(database, text: "")
        _ = try insertFrame(database, text: nil)
        #expect(try indexedRows(database) == 1)
        #expect(try matches("budget", in: database) == [indexed])
        #expect(try matches("app_name:Notes", in: database) == [indexed])
    }

    @Test func updateReindexes() throws {
        let id = try insertFrame(database, text: "first draft")
        try database.execute("UPDATE frames SET full_text = 'final version' WHERE id = \(id)")
        #expect(try matches("draft", in: database).isEmpty)
        #expect(try matches("final", in: database) == [id])

        try database.execute("UPDATE frames SET app_name = 'Pages' WHERE id = \(id)")
        #expect(try matches("app_name:Pages", in: database) == [id])
        #expect(try matches("app_name:Notes", in: database).isEmpty)

        try database.execute("UPDATE frames SET full_text = '' WHERE id = \(id)")
        #expect(try matches("final", in: database).isEmpty)
        #expect(try indexedRows(database) == 0)

        let unindexed = try insertFrame(database, text: nil)
        try database.execute("UPDATE frames SET full_text = 'late text' WHERE id = \(unindexed)")
        #expect(try matches("late", in: database) == [unindexed])
        try checkIntegrity(database)
    }

    @Test func deleteRemovesFromResults() throws {
        let kept = try insertFrame(database, text: "invoice march")
        let deleted = try insertFrame(database, text: "invoice april")
        try database.execute("DELETE FROM frames WHERE id = \(deleted)")
        #expect(try matches("invoice", in: database) == [kept])
        #expect(try matches("april", in: database).isEmpty)
        try checkIntegrity(database)
    }

    /// FTS5's `integrity-check` throws if the index is inconsistent. Without `rank = 1` it does not
    /// require every `frames` row to be indexed, which the triggers deliberately avoid for empty text.
    private func checkIntegrity(_ database: AppDatabase) throws {
        try database.execute("INSERT INTO frames_fts(frames_fts) VALUES('integrity-check')")
    }
}
