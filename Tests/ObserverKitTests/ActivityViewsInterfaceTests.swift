import Foundation
import ObserverKit
import SQLite3
import Testing

/// The data door, seen from outside: `db.sqlite` opened read-only through the system SQLite, as
/// any other process would, while an observer holds it. Which values the views hold is tested in
/// `ObserverCoreTests`, which can write rows.
@MainActor
@Suite struct ActivityViewsInterfaceTests {
    static let viewColumns: [(view: String, columns: [String])] = [
        ("activity_events", [
            "id", "occurred_at", "kind", "app_name", "window_title", "browser_url", "text", "clipboard_action",
            "mouse_button", "click_count", "x", "y", "scroll_dx", "scroll_dy", "key_code", "modifiers",
            "element_role", "element_name", "element_value", "element_description", "element_bounds",
            "element_ancestors", "frame_id", "recording_session_id",
        ]),
        ("activity_frames", [
            "id", "captured_at", "app_name", "window_title", "browser_url", "screen_text", "text_source",
            "screenshot_path", "trigger",
        ]),
        ("activity_frame_search", ["frame_id", "screen_text", "rank"]),
    ]

    @Test func viewsHaveTheSpecColumnsInOrder() async throws {
        let sandbox = ObserverTests.Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        do {  // the reader closes before the observer shuts down and the sandbox is removed
            let reader = try ReadOnlyConnection(sandbox.directory.appendingPathComponent("db.sqlite"))
            for (view, columns) in Self.viewColumns {
                // `PRAGMA table_info` columns: cid, name, type, notnull, dflt_value, pk.
                #expect(try reader.rows("PRAGMA table_info(\(view))").map { $0[1] } == columns, "\(view)")
            }
        }
        await observer.shutdown()
    }

    @Test func specQueriesRunOnAReadOnlyConnection() async throws {
        let sandbox = ObserverTests.Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        do {  // the reader closes before the observer shuts down and the sandbox is removed
            let reader = try ReadOnlyConnection(sandbox.directory.appendingPathComponent("db.sqlite"))
            #expect(reader.isReadOnly)
            #expect(try reader.rows("SELECT count(*) FROM activity_events") == [["0"]])
            let search = try reader.rows("""
                SELECT f.* FROM activity_frame_search s JOIN activity_frames f ON f.id = s.frame_id
                WHERE s.screen_text MATCH 'claude' ORDER BY s.rank
                """)
            #expect(search.isEmpty)
        }
        await observer.shutdown()
    }
}

/// A read-only connection through the system `SQLite3` C API.
private final class ReadOnlyConnection {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private var db: OpaquePointer?

    init(_ url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { throw failure() }
    }

    deinit {
        sqlite3_close(db)
    }

    var isReadOnly: Bool { sqlite3_db_readonly(db, "main") == 1 }

    /// Every row of `sql`, each column as text (nil for NULL).
    func rows(_ sql: String) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw failure() }
        defer { sqlite3_finalize(statement) }
        var rows: [[String?]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append((0..<sqlite3_column_count(statement)).map { column in
                    sqlite3_column_text(statement, column).map { String(cString: $0) }
                })
            case SQLITE_DONE:
                return rows
            default:
                throw failure()
            }
        }
    }

    private func failure() -> Failure {
        Failure(description: String(cString: sqlite3_errmsg(db)))
    }
}
