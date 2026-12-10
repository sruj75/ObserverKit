import Foundation
import GRDB
import os

/// Writes `ui_events` in batches and `frames` with their snapshot, linking each frame to the events
/// that caused it.
///
/// - Events are buffered and written when 100 are pending or 1 s after the oldest pending one,
///   at most 100 per transaction. A failed batch stays buffered and is retried every second;
///   beyond 1000 pending events the oldest are dropped.
/// - `insertFrame` first writes pending events, then stores the frame and sets `frame_id` on the
///   events of its trigger tokens, which are resolved through the rowids of the last 1000 events.
/// - Database writes run synchronously on the actor, so a flush never interleaves with another
///   flush or frame insert.
public actor EventWriter {
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    public static let maxBatch = 100
    public static let flushDelay: Duration = .seconds(1)
    public static let maxPending = 1000
    /// Tokens kept for frame linking: the last 1000 stored events.
    public static let tokenCapacity = 1000

    private struct PendingEvent: Sendable {
        let token: UUID
        let row: UIEvent.Columns
    }

    private static let logger = Logger(subsystem: "com.neuroprod.observer", category: "storage")

    private let database: AppDatabase
    private let snapshots: SnapshotStore?
    private let sleep: Sleep
    private var pending: [PendingEvent] = []
    /// Set while the last flush failed; the timer retries, so a new event does not.
    private var flushFailing = false
    private var timer: Task<Void, Never>?
    private var rowIDs = TokenRowMap(capacity: tokenCapacity)

    /// `snapshots` nil: frames are stored without a snapshot (no Screen Recording). `sleep` waits
    /// out the flush timer; tests replace it.
    public init(
        database: AppDatabase,
        snapshots: SnapshotStore?,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) }
    ) {
        self.database = database
        self.snapshots = snapshots
        self.sleep = sleep
    }

    /// Number of events waiting to be written.
    public var pendingCount: Int { pending.count }

    public func append(_ event: UIEvent) {
        pending.append(PendingEvent(token: event.token, row: event.columns))
        dropOverflow()
        if pending.count >= Self.maxBatch && !flushFailing {
            flush()
        } else {
            armTimer()
        }
    }

    /// Writes every pending event, at most `maxBatch` per transaction. Returns false if a write
    /// failed; the unwritten events stay pending and the timer retries them.
    @discardableResult
    public func flush() -> Bool {
        while !pending.isEmpty {
            let batch = pending.prefix(Self.maxBatch)
            do {
                let ids = try database.pool.write { db in
                    try batch.map { try Self.insert($0.row, db) }
                }
                pending.removeFirst(batch.count)
                for (event, id) in zip(batch, ids) {
                    rowIDs.insert(event.token, rowID: id)
                }
            } catch {
                Self.logger.error("ui_events write of \(batch.count) events failed: \(error, privacy: .public)")
                flushFailing = true
                armTimer()
                return false
            }
        }
        flushFailing = false
        cancelTimer()
        return true
    }

    /// Stores a frame, with its JPEG when one is given and a `SnapshotStore` is configured, and
    /// links the events of `tokens` to it. Pending events are written first. If the row cannot be
    /// stored, the JPEG is deleted and the error rethrown. Returns the frame's id.
    public func insertFrame(_ frame: FrameRecord, jpeg: Data? = nil, tokens: [UUID] = []) throws -> Int64 {
        let rows = flushedRows(for: tokens)
        var snapshot: URL?
        if let jpeg, let snapshots {
            snapshot = try snapshots.write(jpeg: jpeg, timestamp: frame.timestamp, displayID: frame.displayID)
        }
        do {
            return try database.pool.write { [snapshot] db in
                try Self.insert(frame, snapshotPath: snapshot?.path, db)
                let frameID = db.lastInsertedRowID
                try Self.link(rows, to: frameID, db)
                return frameID
            }
        } catch {
            if let snapshot { snapshots?.remove(snapshot) }
            throw error
        }
    }

    /// Links the events of `tokens` to an already stored frame: the scheduler's debounced case,
    /// where the screen is unchanged since that frame. Pending events are written first.
    public func link(tokens: [UUID], toFrame frameID: Int64) throws {
        let rows = flushedRows(for: tokens)
        guard !rows.isEmpty else { return }
        try database.pool.write { db in try Self.link(rows, to: frameID, db) }
    }

    /// Stops the timer and writes pending events. Call on quit, after input observation stopped.
    @discardableResult
    public func shutdown() -> Bool {
        cancelTimer()
        return flush()
    }

    // MARK: Buffer and timer

    /// Writes pending events, then resolves `tokens` to `ui_events` ids. Events still unwritten
    /// after a failed write, or older than the last `tokenCapacity`, are not resolved.
    private func flushedRows(for tokens: [UUID]) -> [Int64] {
        flush()
        return tokens.compactMap { rowIDs[$0] }
    }

    private func dropOverflow() {
        let excess = pending.count - Self.maxPending
        guard excess > 0 else { return }
        pending.removeFirst(excess)
        Self.logger.warning("ui_events buffer full; dropped the \(excess) oldest events")
    }

    /// Arms the flush timer if it is not running: it fires `flushDelay` after the oldest pending event.
    private func armTimer() {
        guard timer == nil, !pending.isEmpty else { return }
        timer = Task { [sleep] in
            do { try await sleep(Self.flushDelay) } catch { return }
            await self.timerFired()
        }
    }

    private func timerFired() {
        guard !Task.isCancelled else { return }
        timer = nil
        flush()
    }

    private func cancelTimer() {
        timer?.cancel()
        timer = nil
    }

    // MARK: SQL

    private static func insert(_ row: UIEvent.Columns, _ db: Database) throws -> Int64 {
        let statement = try db.cachedStatement(sql: """
            INSERT INTO ui_events (
                timestamp, session_id, relative_ms, event_type, x, y, delta_x, delta_y, button,
                click_count, key_code, modifiers, text_content, text_length, app_name, app_pid,
                window_title, browser_url, element_role, element_name, element_value,
                element_description, element_bounds, element_ancestors
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        let values: [(any DatabaseValueConvertible)?] = [
            DBTimestamp.string(row.timestamp), row.sessionID.uuidString.lowercased(), row.relativeMs,
            row.eventType.rawValue, row.x, row.y, row.deltaX, row.deltaY, row.button,
            row.clickCount, row.keyCode, row.modifiers, row.textContent, row.textLength, row.appName, row.appPID,
            row.windowTitle, row.browserURL, row.elementRole, row.elementName, row.elementValue,
            row.elementDescription, row.elementBounds, row.elementAncestors,
        ]
        try statement.execute(arguments: StatementArguments(values))
        return db.lastInsertedRowID
    }

    private static func insert(_ frame: FrameRecord, snapshotPath: String?, _ db: Database) throws {
        let statement = try db.cachedStatement(sql: """
            INSERT INTO frames (
                timestamp, device_name, app_name, window_name, browser_url, focused, snapshot_path,
                accessibility_text, full_text, text_source, capture_trigger, content_hash
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """)
        let values: [(any DatabaseValueConvertible)?] = [
            DBTimestamp.string(frame.timestamp), frame.deviceName, frame.appName, frame.windowName,
            frame.browserURL, frame.focused, snapshotPath, frame.accessibilityText, frame.fullText,
            frame.textSource?.rawValue, frame.captureTrigger.rawValue, frame.contentHash,
        ]
        try statement.execute(arguments: StatementArguments(values))
    }

    /// Screenpipe's `UpdateUiEventFrameId`: an event already linked keeps its frame, and an event is
    /// linked only to a frame of the same app, window title and (when the event has one) URL, so a
    /// late capture cannot claim events from another window. Events without a window title, such as
    /// `app_switch`, therefore stay unlinked, as in screenpipe.
    private static func link(_ rows: [Int64], to frameID: Int64, _ db: Database) throws {
        let statement = try db.cachedStatement(sql: """
            UPDATE ui_events SET frame_id = :frame WHERE id = :row AND frame_id IS NULL
              AND EXISTS (SELECT 1 FROM frames f WHERE f.id = :frame
                AND NULLIF(ui_events.app_name, '') = NULLIF(f.app_name, '')
                AND NULLIF(ui_events.window_title, '') = NULLIF(f.window_name, '')
                AND (NULLIF(ui_events.browser_url, '') IS NULL
                     OR ui_events.browser_url = NULLIF(f.browser_url, '')))
            """)
        for row in rows {
            try statement.execute(arguments: ["frame": frameID, "row": row])
        }
    }
}

/// Token → `ui_events.id` for the most recently stored events, oldest evicted first.
struct TokenRowMap {
    let capacity: Int
    private var rowIDs: [UUID: Int64] = [:]
    private var order: [UUID] = []
    private var head = 0

    init(capacity: Int) {
        self.capacity = capacity
    }

    var count: Int { rowIDs.count }

    subscript(token: UUID) -> Int64? { rowIDs[token] }

    mutating func insert(_ token: UUID, rowID: Int64) {
        if rowIDs.updateValue(rowID, forKey: token) == nil {
            order.append(token)
        }
        while rowIDs.count > capacity {
            rowIDs[order[head]] = nil
            head += 1
        }
        if head >= capacity {
            order.removeFirst(head)
            head = 0
        }
    }
}
