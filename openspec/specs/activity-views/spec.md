# activity-views Specification

## Purpose

The data door of ObserverKit: the read-only SQL views in `db.sqlite` that other code (the host app, an agent, scripts) reads to see recorded activity. The views are the only supported way to read the data; the tables behind them are private.

## Requirements

### Requirement: Public views
The database SHALL contain three views: `activity_events`, `activity_frames` and `activity_frame_search`. They SHALL be created by a migration, so every database has them as soon as an observer has opened it. These views SHALL be the only supported way to read recorded activity.

#### Scenario: Fresh database
- **WHEN** an observer is created on an empty data directory
- **THEN** `db.sqlite` contains the views `activity_events`, `activity_frames` and `activity_frame_search`

### Requirement: Single writer
Only ObserverKit SHALL write to `db.sqlite`. Other processes SHALL be able to open it read-only and query the views while the observer is recording.

#### Scenario: Reading while recording
- **WHEN** another process opens `db.sqlite` read-only and runs `SELECT count(*) FROM activity_events` while the observer records
- **THEN** the query succeeds and returns the current count

### Requirement: activity_events columns
`activity_events` SHALL have exactly these columns, in this order: `id`, `occurred_at`, `kind`, `app_name`, `window_title`, `browser_url`, `text`, `clipboard_action`, `mouse_button`, `click_count`, `x`, `y`, `scroll_dx`, `scroll_dy`, `key_code`, `modifiers`, `element_role`, `element_name`, `element_value`, `element_description`, `element_bounds`, `element_ancestors`, `frame_id`, `recording_session_id`.

#### Scenario: Checking the columns
- **WHEN** `PRAGMA table_info(activity_events)` is run
- **THEN** it lists exactly those columns in that order

### Requirement: activity_frames columns
`activity_frames` SHALL have exactly these columns, in this order: `id`, `captured_at`, `app_name`, `window_title`, `browser_url`, `screen_text`, `text_source`, `screenshot_path`, `trigger`.

#### Scenario: Checking the columns
- **WHEN** `PRAGMA table_info(activity_frames)` is run
- **THEN** it lists exactly those columns in that order

### Requirement: Timestamps
`occurred_at` and `captured_at` SHALL be UTC ISO-8601 text with milliseconds, such as `2026-12-05T10:00:00.123Z`, so comparing them as strings orders them by time.

#### Scenario: A click's time
- **WHEN** a click happens at 10:00:00.123 UTC
- **THEN** its `occurred_at` is `2026-12-05T10:00:00.123Z` on that date

### Requirement: Event kinds
`kind` SHALL be one of `click`, `move`, `scroll`, `key`, `text`, `app_switch`, `window_focus` or `clipboard`. Fields that do not apply to a kind SHALL be null.

#### Scenario: A click row
- **WHEN** a click is stored
- **THEN** its `kind` is `click`, `x`, `y`, `mouse_button` and `click_count` are set, and `text`, `scroll_dx` and `scroll_dy` are null

### Requirement: Event text
`text` SHALL hold the typed text of a `text` event and the clipboard content of a `clipboard` event, and SHALL be null for every other kind. It SHALL be null on a `clipboard` event when clipboard-content recording is off.

#### Scenario: App switch has no text
- **WHEN** the user switches to Safari
- **THEN** the `app_switch` row has `app_name` "Safari" and a null `text`

### Requirement: Readable value encodings
`clipboard_action` SHALL be `copy`, `cut`, `paste` or `changed` (a pasteboard change from no recognised shortcut). `mouse_button` SHALL be `left` or `right`. `modifiers` SHALL be a bitmask: 1 shift, 2 control, 4 option, 8 command, 16 caps lock, 32 fn. `element_bounds` SHALL be a JSON object `{"x","y","width","height"}` and `element_ancestors` a JSON array of `{"role","name"}` objects for the element's containers, outermost first (`name` may be missing).

#### Scenario: Copy with Cmd+C
- **WHEN** the user copies text with Cmd+C
- **THEN** a `clipboard` row with `clipboard_action` "copy" is stored

#### Scenario: Right click
- **WHEN** the user right-clicks a button
- **THEN** its row has `mouse_button` "right"

### Requirement: Frame fields
`screen_text` SHALL be the frame's text from Accessibility, OCR or both, as named by `text_source` (`accessibility`, `ocr` or `hybrid`), and null when none was read. `screenshot_path` SHALL be the absolute path of the frame's JPEG, and null when no screenshot was stored. `trigger` SHALL name why the frame was captured: `app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `visual_change`, `idle` or `manual`.

#### Scenario: Frame without Screen Recording
- **WHEN** a frame is stored while Screen Recording is not granted
- **THEN** its `screenshot_path` is null and its `screen_text` comes from Accessibility

### Requirement: Event-to-frame link
`frame_id` SHALL be the `id` of the `activity_frames` row captured for the event, or null when none was. It MAY be filled in after the event row first appears, once its frame is stored, and SHALL NOT change after that.

#### Scenario: Click followed by its frame
- **WHEN** a click is stored and its frame is stored half a second later
- **THEN** the click's `frame_id` is null at first and then equals that frame's `id`

### Requirement: Recording sessions
`recording_session_id` SHALL be the same for every event of one recording session. A new session SHALL start whenever an observer starts and whenever recording resumes after a pause, a screen lock, the screensaver or sleep.

#### Scenario: Resume after pause
- **WHEN** the user pauses, resumes, and then clicks
- **THEN** the click's `recording_session_id` differs from that of events before the pause

### Requirement: Polling by id
In each view, `id` SHALL increase in the order rows are written, and a row's `id` SHALL never change. `occurred_at` order MAY differ from write order. A frame row SHALL never change after it appears. An event row SHALL change only by its `frame_id` being filled in once.

#### Scenario: Polling for new events
- **WHEN** a reader records the highest `id` it has seen and later queries `WHERE id > :last`
- **THEN** it receives every event written since, including a typing burst whose `occurred_at` is earlier than events it already read

### Requirement: How soon rows appear
An event SHALL appear within about 1 second of being complete. A typing burst SHALL be complete once 300 ms pass without a keystroke or the app or window changes, and SHALL carry the time of its first keystroke. A scroll gesture SHALL be complete after a 400 ms gap or 1 second of scrolling. A frame SHALL appear when it is stored.

#### Scenario: Typing then stopping
- **WHEN** the user types a sentence and stops
- **THEN** within about 1.5 seconds of the last keystroke a `text` row with the sentence appears in `activity_events`

### Requirement: Full-text search
`activity_frame_search` SHALL have the columns `frame_id`, `screen_text` and `rank`. `screen_text MATCH :query` SHALL search frames' screen text through the full-text index, and lower `rank` SHALL mean a better match. Frames without screen text SHALL NOT appear in it.

#### Scenario: Searching screen text
- **WHEN** a reader runs `SELECT f.* FROM activity_frame_search s JOIN activity_frames f ON f.id = s.frame_id WHERE s.screen_text MATCH 'claude' ORDER BY s.rank`
- **THEN** it gets the frames whose screen text contains "claude", best match first, and the query plan uses the full-text index

### Requirement: Views only gain columns
A later version SHALL NOT rename, remove, reorder or change the meaning of a view column. It MAY add columns after the existing ones. A rename or removal SHALL be treated as a breaking change to the data contract.

#### Scenario: Upgrading the library
- **WHEN** a database written by an older ObserverKit is opened by a newer one
- **THEN** every column each view had before still exists, in the same position, with the same meaning
