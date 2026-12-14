# Spec Delta

## ADDED Requirements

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

## MODIFIED Requirements

### Requirement: Data location
The system SHALL store its database at `~/Library/Application Support/NeuroprodObserver/db.sqlite` and screenshots under `~/Library/Application Support/NeuroprodObserver/snapshots/YYYY-MM-DD/`, named by the capture's UTC date, creating directories as needed.

#### Scenario: First launch
- **WHEN** a host app creates an observer for the first time
- **THEN** the data directory and an initialized database exist at that location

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

## REMOVED Requirements

### Requirement: Readable while recording
**Reason**: Outside readers no longer query the raw tables. Reading while recording is now part of the public data contract.
**Migration**: See the `activity-views` requirement "Single writer": other processes open `db.sqlite` read-only and query `activity_events`, `activity_frames` and `activity_frame_search`.
