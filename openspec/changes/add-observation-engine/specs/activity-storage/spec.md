# Spec Delta

## Purpose

Defines the local on-disk data model for observed activity — the SQLite tables, their screenpipe-compatible names, screenshot file layout, and write durability — so other tools and future features can rely on it.

## ADDED Requirements

### Requirement: Data location
The system SHALL store its database at `~/Library/Application Support/NeuroprodObserver/db.sqlite` and screenshots under `~/Library/Application Support/NeuroprodObserver/snapshots/YYYY-MM-DD/`, creating directories as needed.

#### Scenario: First launch
- **WHEN** the app launches for the first time
- **THEN** the data directory and an initialized database exist at that location

### Requirement: Screenpipe-compatible naming
Tables, columns, and `event_type` / `capture_trigger` / `text_source` values that store the same thing as screenpipe SHALL use screenpipe's names. Columns screenpipe has but we do not use SHALL be omitted.

#### Scenario: Comparing schemas
- **WHEN** the `ui_events` table is inspected
- **THEN** every column also present in screenpipe's `ui_events` has the same name and meaning

### Requirement: frames table
The database SHALL have a `frames` table with columns `id`, `timestamp`, `device_name`, `app_name`, `window_name`, `browser_url`, `focused`, `snapshot_path`, `accessibility_text`, `full_text`, `text_source`, `capture_trigger`, `content_hash`, indexed by `timestamp`, by (`app_name`, `timestamp`), and by (`timestamp`, `device_name`).

#### Scenario: Stored frame row
- **WHEN** a frame is captured on a click in Mail
- **THEN** a `frames` row exists with `capture_trigger` "click", `app_name` "Mail", and an ISO-8601 UTC `timestamp`

### Requirement: Frame full-text index
The database SHALL have an FTS5 index `frames_fts` over `full_text`, `app_name`, `window_name`, `browser_url`, kept in sync with `frames` on insert, update, and delete. Frames with empty `full_text` SHALL NOT be indexed.

#### Scenario: Deleting a frame
- **WHEN** a frame row is deleted
- **THEN** a full-text query no longer returns it

### Requirement: ui_events table
The database SHALL have a `ui_events` table with columns `id`, `timestamp`, `session_id`, `relative_ms`, `event_type`, `x`, `y`, `delta_x`, `delta_y`, `button`, `click_count`, `key_code`, `modifiers`, `text_content`, `text_length`, `app_name`, `app_pid`, `window_title`, `browser_url`, `element_role`, `element_name`, `element_value`, `element_description`, `element_bounds` (JSON `{"x","y","width","height"}`), `element_ancestors` (JSON array), `frame_id`.

#### Scenario: Element bounds format
- **WHEN** a click on a 100×20 button at (10, 30) is stored
- **THEN** `element_bounds` is `{"x":10.0,"y":30.0,"width":100.0,"height":20.0}`, the keys in that order and every number written as a JSON float, as screenpipe writes it

### Requirement: ui_events indexes
The `ui_events` table SHALL be indexed by `timestamp`, `event_type`, `app_name`, `session_id`, and `frame_id`.

#### Scenario: Querying events of one type
- **WHEN** `EXPLAIN QUERY PLAN SELECT * FROM ui_events WHERE event_type = 'click'` is run
- **THEN** the plan uses an index on `event_type`

### Requirement: Versioned migrations
Schema changes SHALL be applied by ordered, named migrations recorded in the database, so an existing database upgrades in place on launch without data loss.

#### Scenario: Relaunch with existing data
- **WHEN** the app is relaunched with an existing database
- **THEN** existing rows are preserved and no migration runs twice

### Requirement: Batched durable writes
UI events SHALL be written in batches of at most 100 events or at most 1 second after the oldest unwritten event, each batch in one transaction. The database SHALL use write-ahead logging. Buffered events SHALL be flushed on normal quit.

#### Scenario: Quit with pending events
- **WHEN** the user clicks twice and quits within 500 ms
- **THEN** both `click` rows are in the database after quit

### Requirement: Readable while recording
Other processes (for example the `sqlite3` CLI) SHALL be able to read the database while the app is recording.

#### Scenario: Querying live
- **WHEN** the user runs `sqlite3 db.sqlite "select count(*) from ui_events"` while recording
- **THEN** the query succeeds and returns the current count

### Requirement: Orphan-free snapshots
A screenshot file SHALL be written only for a frame that is stored. If storing the frame row fails, its screenshot file SHALL be removed.

#### Scenario: Database write failure
- **WHEN** inserting a frame row fails after its JPEG was written
- **THEN** the JPEG file is deleted
