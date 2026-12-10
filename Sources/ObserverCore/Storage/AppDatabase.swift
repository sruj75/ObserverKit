import Foundation
import GRDB

/// Today's totals shown in the menu.
public struct ActivityCounts: Sendable, Equatable {
    public var frames: Int
    public var events: Int

    public init(frames: Int, events: Int) {
        self.frames = frames
        self.events = events
    }
}

/// The SQLite database: a GRDB `DatabasePool` in WAL mode with a 5 s busy timeout, so the menu and
/// outside readers such as the `sqlite3` CLI can read while the app writes. The schema is screenpipe's `frames`,
/// `frames_fts` and `ui_events`, without the columns we don't use.
public final class AppDatabase: Sendable {
    /// `~/Library/Application Support/NeuroprodObserver`.
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("NeuroprodObserver", isDirectory: true)
    }

    public static let fileName = "db.sqlite"

    let pool: DatabasePool

    /// Opens (creating it and its folder if needed) the database at `path` and applies pending migrations.
    public init(path: String) throws {
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: path).deletingLastPathComponent(), withIntermediateDirectories: true
        )
        var configuration = Configuration()
        // 5 s on every connection, pool readers included (GRDB's `busyMode` gives those 10 s).
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA busy_timeout = 5000")
        }
        pool = try DatabasePool(path: path, configuration: configuration)
        try Self.migrator.migrate(pool)
    }

    /// Opens the database in `directory` (by default `defaultDirectory`).
    public static func open(in directory: URL = defaultDirectory) throws -> AppDatabase {
        try AppDatabase(path: directory.appendingPathComponent(fileName).path)
    }

    func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) throws -> T {
        try pool.read(body)
    }

    /// Frames and UI events stored since the start of the local day containing `now`.
    public func todayCounts(now: Date = Date(), calendar: Calendar = .current) throws -> ActivityCounts {
        let since = DBTimestamp.string(calendar.startOfDay(for: now))
        return try pool.read { db in
            ActivityCounts(
                frames: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM frames WHERE timestamp >= ?", arguments: [since]) ?? 0,
                events: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ui_events WHERE timestamp >= ?", arguments: [since]) ?? 0
            )
        }
    }

    /// Ordered, named migrations. Never edit one that has shipped; add a new one.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1_frames") { db in
            try db.execute(sql: framesSchema)
        }
        migrator.registerMigration("v1_ui_events") { db in
            try db.execute(sql: uiEventsSchema)
        }
        return migrator
    }

    /// Screenpipe's `frames` (migration `20260220000000_event_driven_capture` plus `full_text`)
    /// without video chunks, sync, redaction and element columns, its indexes on `timestamp`,
    /// (`app_name`, `timestamp`) and (`timestamp`, `device_name`), and `frames_fts` with its
    /// triggers from `20260415000000_frames_fts_external_content`.
    private static let framesSchema = """
        CREATE TABLE frames (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp TIMESTAMP NOT NULL,
            device_name TEXT NOT NULL DEFAULT '',
            app_name TEXT DEFAULT NULL,
            window_name TEXT DEFAULT NULL,
            browser_url TEXT DEFAULT NULL,
            focused BOOLEAN DEFAULT NULL,
            snapshot_path TEXT DEFAULT NULL,
            accessibility_text TEXT DEFAULT NULL,
            full_text TEXT DEFAULT NULL,
            text_source TEXT DEFAULT NULL,
            capture_trigger TEXT DEFAULT NULL,
            content_hash INTEGER DEFAULT NULL
        );

        CREATE INDEX idx_frames_timestamp ON frames(timestamp);
        CREATE INDEX idx_frames_app_name_timestamp ON frames(app_name, timestamp);
        CREATE INDEX idx_frames_timestamp_device ON frames(timestamp, device_name);

        CREATE VIRTUAL TABLE frames_fts USING fts5(
            full_text,
            app_name,
            window_name,
            browser_url,
            content='frames',
            content_rowid='id',
            tokenize='unicode61'
        );

        CREATE TRIGGER frames_ai AFTER INSERT ON frames
        WHEN NEW.full_text IS NOT NULL AND NEW.full_text != ''
        BEGIN
            INSERT INTO frames_fts(rowid, full_text, app_name, window_name, browser_url)
            VALUES (
                NEW.id,
                NEW.full_text,
                COALESCE(NEW.app_name, ''),
                COALESCE(NEW.window_name, ''),
                COALESCE(NEW.browser_url, '')
            );
        END;

        CREATE TRIGGER frames_ad AFTER DELETE ON frames
        WHEN OLD.full_text IS NOT NULL AND OLD.full_text != ''
        BEGIN
            INSERT INTO frames_fts(frames_fts, rowid, full_text, app_name, window_name, browser_url)
            VALUES (
                'delete',
                OLD.id,
                OLD.full_text,
                COALESCE(OLD.app_name, ''),
                COALESCE(OLD.window_name, ''),
                COALESCE(OLD.browser_url, '')
            );
        END;

        CREATE TRIGGER frames_au AFTER UPDATE OF full_text, app_name, window_name, browser_url ON frames
        BEGIN
            INSERT INTO frames_fts(frames_fts, rowid, full_text, app_name, window_name, browser_url)
            SELECT
                'delete',
                OLD.id,
                OLD.full_text,
                COALESCE(OLD.app_name, ''),
                COALESCE(OLD.window_name, ''),
                COALESCE(OLD.browser_url, '')
            WHERE OLD.full_text IS NOT NULL AND OLD.full_text != '';

            INSERT INTO frames_fts(rowid, full_text, app_name, window_name, browser_url)
            SELECT
                NEW.id,
                NEW.full_text,
                COALESCE(NEW.app_name, ''),
                COALESCE(NEW.window_name, ''),
                COALESCE(NEW.browser_url, '')
            WHERE NEW.full_text IS NOT NULL AND NEW.full_text != '';
        END;
        """

    /// Screenpipe's `ui_events` (migration `20250202000000` plus `element_ancestors` from
    /// `20260702130000`) without `element_automation_id` and the sync columns, and its indexes.
    private static let uiEventsSchema = """
        CREATE TABLE ui_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
            session_id TEXT,
            relative_ms INTEGER NOT NULL DEFAULT 0,
            event_type TEXT NOT NULL,
            x INTEGER,
            y INTEGER,
            delta_x INTEGER,
            delta_y INTEGER,
            button INTEGER,
            click_count INTEGER,
            key_code INTEGER,
            modifiers INTEGER,
            text_content TEXT,
            text_length INTEGER,
            app_name TEXT,
            app_pid INTEGER,
            window_title TEXT,
            browser_url TEXT,
            element_role TEXT,
            element_name TEXT,
            element_value TEXT,
            element_description TEXT,
            element_bounds TEXT,
            element_ancestors TEXT,
            frame_id INTEGER
        );

        CREATE INDEX idx_ui_events_timestamp ON ui_events(timestamp);
        CREATE INDEX idx_ui_events_event_type ON ui_events(event_type);
        CREATE INDEX idx_ui_events_app_name ON ui_events(app_name);
        CREATE INDEX idx_ui_events_session_id ON ui_events(session_id);
        CREATE INDEX idx_ui_events_frame_id ON ui_events(frame_id);
        """
}
