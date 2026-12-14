# activity-storage Specification

## Purpose

Defines the local on-disk data model for observed activity — the SQLite tables, screenshot file layout, and write durability — so other tools and future features can rely on it.

## Requirements

### Requirement: Data location
The system SHALL store its database at `~/Library/Application Support/NeuroprodObserver/db.sqlite` and screenshots under `~/Library/Application Support/NeuroprodObserver/snapshots/YYYY-MM-DD/`, named by the capture's UTC date, creating directories as needed.

#### Scenario: First launch
- **WHEN** a host app creates an observer for the first time
- **THEN** the data directory and an initialized database exist at that location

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
- **THEN** `element_bounds` is a JSON object with `x` 10, `y` 30, `width` 100 and `height` 20

### Requirement: ui_events indexes
The `ui_events` table SHALL be indexed by `timestamp`, `event_type`, `app_name`, `session_id`, and `frame_id`.

#### Scenario: Querying events of one type
- **WHEN** `EXPLAIN QUERY PLAN SELECT * FROM ui_events WHERE event_type = 'click'` is run
- **THEN** the plan uses an index on `event_type`

### Requirement: Event-to-frame links
An event's `frame_id` SHALL be set only while it is null, and only to a frame with the event's app name and window title, and with its URL when the event has one. Events without a window title, such as `app_switch` rows, SHALL stay unlinked.

#### Scenario: Capture of another window
- **WHEN** a click in a Mail window and a frame of a Safari window are linked by the same trigger
- **THEN** the click's `frame_id` stays null

### Requirement: Versioned migrations
Schema changes SHALL be applied by ordered, named migrations recorded in the database, so an existing database upgrades in place when an observer is created, without data loss.

#### Scenario: Relaunch with existing data
- **WHEN** a host app creates an observer on an existing database
- **THEN** existing rows are preserved and no migration runs twice

### Requirement: Batched durable writes
UI events SHALL be written within 1 second of the oldest unwritten event, or as soon as 100 are unwritten, with at most 100 events per transaction. The database SHALL use write-ahead logging. Buffered events SHALL be flushed when the observer shuts down.

#### Scenario: Quit with pending events
- **WHEN** the user clicks twice and the host app shuts the observer down within 500 ms
- **THEN** both clicks are in the database after shutdown

### Requirement: Orphan-free snapshots
A screenshot file SHALL be written only for a frame that is stored. If storing the frame row fails, its screenshot file SHALL be removed.

#### Scenario: Database write failure
- **WHEN** inserting a frame row fails after its JPEG was written
- **THEN** the JPEG file is deleted

### Requirement: Tables are internal
The `frames`, `ui_events` and `frames_fts` tables, their columns, indexes and triggers SHALL be internal to ObserverKit and MAY change in any release. Code outside ObserverKit SHALL read recorded activity only through the views defined by the `activity-views` capability.

#### Scenario: Internal column renamed
- **WHEN** a later migration renames an internal `ui_events` column
- **THEN** no supported reader breaks, because `activity_events` keeps its columns

### Requirement: Migrations keep the views
Any migration that changes `frames`, `ui_events` or `frames_fts` SHALL recreate the views in the same migration, so that each view keeps every column it had, in the same position and with the same meaning.

#### Scenario: Adding a frames column
- **WHEN** a migration adds a column to `frames`
- **THEN** after it runs, `PRAGMA table_info(activity_frames)` lists the same columns as before, in the same order
