import Foundation
import GRDB

/// The SQLite database: a GRDB `DatabasePool` in WAL mode with a 5 s busy timeout, so outside
/// readers such as the `sqlite3` CLI can read while the observer writes.
package final class AppDatabase: Sendable {
    /// `~/Library/Application Support/NeuroprodObserver`.
    package static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("NeuroprodObserver", isDirectory: true)
    }

    package static let fileName = "db.sqlite"

    let pool: DatabasePool

    /// Opens (creating it and its folder if needed) the database at `path` and applies pending migrations.
    package init(path: String) throws {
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
    package static func open(in directory: URL = defaultDirectory) throws -> AppDatabase {
        try AppDatabase(path: directory.appendingPathComponent(fileName).path)
    }

    func read<T: Sendable>(_ body: @Sendable (Database) throws -> T) throws -> T {
        try pool.read(body)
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
        migrator.registerMigration("v2_activity_views") { db in
            try createActivityViews(db)
        }
        return migrator
    }

    /// Drops and recreates the public views `activity_events`, `activity_frames` and
    /// `activity_frame_search` from their one definition. A migration that changes `frames`,
    /// `ui_events` or `frames_fts` must call this, after its table changes, so every view keeps its
    /// columns in the same order with the same meaning. Views only gain columns, appended at the end.
    static func createActivityViews(_ db: Database) throws {
        try db.execute(sql: activityViewsSchema)
    }

    /// The public data contract. The views translate internal encodings: clipboard operations stored
    /// as ASCII codes in `modifiers`, `button` 0/1, and `text_content` reused for the app name or
    /// window title of `app_switch` and `window_focus` rows.
    ///
    /// `activity_frame_search` selects from `frames_fts` alone, so SQLite flattens it into the
    /// reader's query and `screen_text MATCH :q` uses the full-text index. A scan without MATCH
    /// reads the external content, every `frames` row, so the `WHERE` keeps frames without text out.
    private static let activityViewsSchema = """
        DROP VIEW IF EXISTS activity_events;
        DROP VIEW IF EXISTS activity_frames;
        DROP VIEW IF EXISTS activity_frame_search;

        CREATE VIEW activity_events AS SELECT
            id,
            timestamp AS occurred_at,
            event_type AS kind,
            app_name,
            window_title,
            browser_url,
            CASE WHEN event_type IN ('text', 'clipboard') THEN text_content END AS text,
            CASE WHEN event_type = 'clipboard' THEN CASE modifiers
                WHEN 99 THEN 'copy' WHEN 120 THEN 'cut' WHEN 118 THEN 'paste' WHEN 112 THEN 'changed'
            END END AS clipboard_action,
            CASE WHEN event_type = 'click' THEN CASE button
                WHEN 0 THEN 'left' WHEN 1 THEN 'right'
            END END AS mouse_button,
            click_count,
            x,
            y,
            delta_x AS scroll_dx,
            delta_y AS scroll_dy,
            key_code,
            CASE WHEN event_type IN ('click', 'key') THEN modifiers END AS modifiers,
            element_role,
            element_name,
            element_value,
            element_description,
            element_bounds,
            element_ancestors,
            frame_id,
            session_id AS recording_session_id
        FROM ui_events;

        CREATE VIEW activity_frames AS SELECT
            id,
            timestamp AS captured_at,
            app_name,
            window_name AS window_title,
            browser_url,
            NULLIF(full_text, '') AS screen_text,
            text_source,
            snapshot_path AS screenshot_path,
            capture_trigger AS "trigger"
        FROM frames;

        CREATE VIEW activity_frame_search AS SELECT
            rowid AS frame_id,
            full_text AS screen_text,
            rank
        FROM frames_fts
        WHERE full_text != '';
        """

    /// `frames` and its indexes, plus the `frames_fts` full-text index that triggers keep in sync.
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
