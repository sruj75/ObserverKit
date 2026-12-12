# frame-capture Specification

## Purpose

Captures what was on screen at meaningful moments — the focused window's text plus a screenshot of its display — as `frames` rows, driven by user activity instead of a fixed timer.

## Requirements

### Requirement: Capture triggers
The system SHALL capture frames in response to these triggers, recording the trigger name in `capture_trigger`: `app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `visual_change`, `idle`, `manual`. A `key` event requests `key_press` and a `clipboard` event requests `clipboard`; `move` events request no capture.

Screenpipe parity: names as `CaptureTrigger::as_str` in `event_driven_capture.rs`.

#### Scenario: App switch produces a frame
- **WHEN** the user switches from Safari to Mail
- **THEN** a frame is stored with `capture_trigger` "app_switch" and `app_name` "Mail"

#### Scenario: Typing pause produces a frame
- **WHEN** the user stops typing and a typing burst ends
- **THEN** a frame capture is requested with trigger "typing_pause"

#### Scenario: Scroll stop produces a frame
- **WHEN** a scroll gesture ends
- **THEN** a frame capture is requested with trigger "scroll_stop"

#### Scenario: Copy produces a frame request
- **WHEN** the user copies text with Cmd+C
- **THEN** a frame capture is requested with trigger "clipboard"

### Requirement: Trigger merging
Triggers that arrive together SHALL be merged into one request that takes the latest checkpoint trigger (any trigger except `click` and `visual_change`), or the latest trigger when none is a checkpoint, and links every event that requested any of them.

Screenpipe parity: as `reduce_drained_triggers` in `event_driven_capture.rs`.

#### Scenario: Copy followed by a click
- **WHEN** a `clipboard` trigger and a `click` trigger arrive together
- **THEN** one capture with trigger "clipboard" is requested and both events are linked to its frame

### Requirement: Capture loop
The capture loop SHALL buffer requested triggers, keeping the newest 4096, and on each pass sleep 250 ms when none is buffered, then drain and merge everything buffered. A pass that drains nothing SHALL check, in order, for an idle capture, a held soft checkpoint past its floor, and a visual check.

Screenpipe parity: `event_driven_capture_loop` (`poll_interval` 250 ms, sleep-then-drain instead of awaiting the channel), `TRIGGER_CHANNEL_BUFFER`, `poll_activity`, `pending_checkpoint`.

#### Scenario: Click while idle
- **WHEN** the user clicks after a quiet period
- **THEN** its capture starts within about 250 ms

#### Scenario: Idle with a held checkpoint
- **WHEN** an idle capture is due while a copy's checkpoint is held
- **THEN** one "idle" capture runs and the copy's event is linked to its frame

### Requirement: Idle fallback
When no capture has been attempted for 30 seconds while recording, the system SHALL request a capture with trigger `idle`. Every attempt counts, including one skipped by dedup and one that failed.

Screenpipe parity: as `needs_idle_capture`, with `mark_captured` after every attempt.

#### Scenario: Reading without input
- **WHEN** the user reads a document for 65 seconds without any input
- **THEN** at least two frames with trigger "idle" are requested in that period

### Requirement: Visual change check
While recording, the system SHALL check for a screen change without input every 3 seconds, only when no other trigger is pending, the 200 ms debounce has passed, and no key has gone down for 6 seconds. A check compares the stream's latest frame with the reference frame.

Screenpipe parity: `should_run_visual_check`, `visual_check_interval_ms` (3 s), `quiet_activity_window_ms` (twice the interval), `cached_monitor_preview`.

#### Scenario: Typing suppresses the check
- **WHEN** the user has typed within the last 6 seconds
- **THEN** no visual check runs

#### Scenario: Reading without input
- **WHEN** the user reads without input for 10 seconds
- **THEN** a visual check runs about every 3 seconds

### Requirement: Visual check frame
A visual check SHALL use the stream's latest frame, or a one-off screenshot when the stream has no frame, as a capture that does not need fresh pixels does. If getting the frame fails or takes over 10 seconds, the check SHALL find no change and still count.

Screenpipe parity: `cached_monitor_preview`, falling back to `capture_monitor_image`, within `VISUAL_PROBE_TIMEOUT` (10 s).

#### Scenario: Stream not running yet
- **WHEN** a check is due before the stream has delivered a frame
- **THEN** the check compares a one-off screenshot

#### Scenario: Unresponsive ScreenCaptureKit
- **WHEN** getting the frame takes longer than 10 seconds
- **THEN** no `visual_change` is requested and the next check is 3 seconds later

### Requirement: Visual change trigger
A visual check whose difference is above 0.05 SHALL request a capture with trigger `visual_change`. It is neither a hard nor a soft checkpoint: it is debounced and dedup-eligible like `click`, so a video whose window text does not change is stored at most every 30 seconds, and a window without Accessibility text is stored on each change.

Screenpipe parity: `visual_change_threshold` (0.05) and `dedup_applies` outside meetings.

#### Scenario: Chat message while reading
- **WHEN** the user reads without input and a new message appears in the focused chat window
- **THEN** a capture with trigger "visual_change" is requested within about 3 seconds

#### Scenario: Static screen
- **WHEN** nothing on the screen changes between checks
- **THEN** no `visual_change` capture is requested

### Requirement: Frame difference
The difference between two frames SHALL be computed on thumbnails downscaled by 4 with nearest sampling: 0 when the sampled colors hash equal, 1 when there is no reference or the thumbnail size changed, and otherwise the Hellinger distance between the 256-bin grayscale histograms (luma `(2126 r + 7152 g + 722 b) / 10000`, truncated).

Screenpipe parity: `FrameComparer::max_performance()`, `image_compare` `Metric::Hellinger`, `rgb_to_luma`; FNV-1a color hash (equality only).

#### Scenario: Identical frame
- **WHEN** the same frame is compared twice
- **THEN** the first comparison returns 1 and the second returns 0

#### Scenario: Large change
- **WHEN** a black frame is followed by a white frame
- **THEN** the difference is above 0.5

### Requirement: Comparison reference
Each compared frame SHALL become the reference, except one whose colors hash equal to it. The frame of every capture SHALL also become the reference. The reference SHALL be cleared when the captured display changes.

Screenpipe parity: `FrameComparer::compare` and `capture_can_seed_visual_comparer`.

#### Scenario: Captured frame is the reference
- **WHEN** a click captures a frame and the screen then stays the same
- **THEN** the next visual check finds no change

### Requirement: Capture rate limits
Captures SHALL be at least 200 ms apart. Hard checkpoints (`app_switch`, `window_focus`, `scroll_stop`, `idle`, `manual`) and soft checkpoints past their floor SHALL bypass this debounce. A `click` inside the debounce SHALL NOT be captured; its events are linked to the last stored frame when it shows the same window.

Screenpipe parity: as `can_capture` and the debounced branch in `event_driven_capture.rs`, without its HD and power-profile modes.

#### Scenario: Rapid clicks
- **WHEN** the user clicks five times within 150 ms
- **THEN** at most one frame is captured for those clicks

### Requirement: Soft checkpoint floor
Soft checkpoints (`typing_pause`, `key_press`, `clipboard`) SHALL start at least 1.5 seconds after the previous capture of any kind. One arriving sooner SHALL be deferred until then, not dropped: the latest deferred kind is kept, and the next capture of any kind links every deferred event.

Screenpipe parity: as `can_capture_checkpoint` (`CHECKPOINT_MIN_INTERVAL_MS`), `checkpoint_gate` and `defer_checkpoint`.

#### Scenario: Deferred typing checkpoint
- **WHEN** a typing pause occurs 0.5 seconds after a previous typing-pause frame
- **THEN** a capture with trigger "typing_pause" happens about 1 second later

#### Scenario: App switch takes over a deferred checkpoint
- **WHEN** the user copies text 0.2 seconds after a capture and then switches apps
- **THEN** the "app_switch" capture happens at once and no separate "clipboard" capture follows; the copy's event, from the previous window, stays unlinked

### Requirement: Content dedup
The system SHALL skip storing a frame when its content hash equals the previous stored frame's, unless the trigger is `app_switch`, `window_focus`, `scroll_stop`, `idle`, or `manual`, or 30 seconds or more have passed since the last stored frame. A capture with no window text, or whose hash is zero, SHALL never be skipped. An `app_switch` or `window_focus` trigger SHALL clear the previous hash.

Screenpipe parity: as `dedup_applies` and the dedup check in `do_capture`.

#### Scenario: Clicking without changing content
- **WHEN** the user clicks empty space and the window text is unchanged
- **THEN** no new frame row is stored

#### Scenario: App switch always stored
- **WHEN** the user switches away and back to an app with identical text
- **THEN** a frame is stored for each `app_switch`

### Requirement: Content hash
Each frame's `content_hash` SHALL be the FNV-1a 64-bit hash of its Accessibility text's UTF-8 bytes, stored as a signed 64-bit integer, or of the OCR text when there is no Accessibility text.

Screenpipe parity: chosen as `paired_capture`; the hash function differs, since screenpipe's `DefaultHasher` is not stable across releases. Dedup only compares hashes for equality, so behavior is the same.

#### Scenario: Same text, same hash
- **WHEN** two frames have identical Accessibility text
- **THEN** their `content_hash` values are equal

### Requirement: Screenshot stream
Screenshots SHALL come from a persistent ScreenCaptureKit stream of the display containing the focused window, at 2 frames per second without the cursor, keeping only the latest complete frame. All screenshots SHALL exclude, at the source, the observer, running excluded apps and on-screen private windows (see capture-privacy).

Screenpipe parity: `screenshot_privacy/stream.rs` (2 fps). It masks excluded windows on the GPU; we exclude them at the source, as its `sck-rs` stream does.

#### Scenario: Excluded app visible but not focused
- **WHEN** 1Password is open beside the focused Notes window and a frame is captured
- **THEN** the screenshot does not show 1Password's window

### Requirement: Capture resolution
Screens SHALL be captured at the display's native pixel size (its size in points times its pixel scale), including the menu bar on macOS 14.2 and later. OCR and frame comparison SHALL read the native-size image; only the stored JPEG is scaled to 1920 pixels wide.

Screenpipe parity: `capture_max_width` 0 (native) and `max_snapshot_width` 1920; `point_pixel_scale` and `set_include_menu_bar` in `screenshot_privacy/macos.rs`.

#### Scenario: Retina display
- **WHEN** a frame is captured on a 1512×982-point display with scale 2
- **THEN** OCR reads a 3024×1964 image and the stored JPEG is 1920 pixels wide

### Requirement: Fresh frames
`app_switch`, `window_focus`, `click` and `visual_change` captures, and any capture after the focused app changed, SHALL take a one-off screenshot with the stream's content filter, so the pixels are current.

Screenpipe parity: `sck-rs` (whose exclusion filter is ours): `capture_needs_fresh_pixels` → `capture_image_fresh_scaled_excluding` (`ScreenshotManager`).

#### Scenario: Leaving a private window
- **WHEN** the user switches from an incognito Chrome window to a normal Chrome window
- **THEN** the `window_focus` frame's screenshot shows the normal window, not the incognito one

### Requirement: Stream frames
Other captures SHALL use the stream's latest frame, or a one-off screenshot when the stream fails or has no frame within 3 seconds.

Screenpipe parity: `sck-rs` `capture_monitor_async` (stream, then one-off fallback) and `wait_for_frame` (3 s).

#### Scenario: Typing pause
- **WHEN** a "typing_pause" capture runs while the stream is delivering
- **THEN** it uses the stream's latest frame without a new screenshot

### Requirement: Settle after an app change
When the focused app changed since the last screenshot, a capture SHALL wait 750 ms before reading the frame.

Screenpipe parity: `CONTEXT_CAPTURE_SETTLE` and its `context_changed` check on macOS.

#### Scenario: App switch
- **WHEN** the user switches from Safari to Mail
- **THEN** the "app_switch" frame is read 750 ms later and shows Mail

### Requirement: Stream lifecycle
The stream SHALL be recreated, never updated in place, when the excluded set or the focused display changes. It SHALL be released on pause, screen lock, and when focus leaves its display, and rebuilt after unlock, wake, or display reconfiguration. If its callback count stays flat across captures for 4 seconds, it SHALL be rebuilt, at most once every 30 seconds.

Screenpipe parity: `should_release_on_pause_entry`, `release_screenshot_stream`, `stream_invalidation`, `StreamLivenessWatch`.

#### Scenario: Frozen stream
- **WHEN** the stream stops calling back for more than 4 seconds while captures continue
- **THEN** the stream is rebuilt and later captures get new frames

#### Scenario: Pause releases the stream
- **WHEN** the user pauses recording
- **THEN** the stream is stopped until recording resumes

### Requirement: Focused display only
Each capture SHALL screenshot only the display containing the focused window (falling back to the display under the pointer), storing that display's identifier in `device_name` and `focused` = true.

#### Scenario: Two monitors
- **WHEN** the focused window is on the external monitor
- **THEN** the frame's screenshot shows only the external monitor and `device_name` identifies it

### Requirement: Accessibility text
Each frame SHALL store the visible text of the focused window, read through the Accessibility API, in `accessibility_text`, and its window and app identity in `app_name`, `window_name`, and `browser_url`. The text walk SHALL be bounded so a slow app cannot stall capture.

#### Scenario: Text from a native app
- **WHEN** a frame is captured while a Notes document is focused
- **THEN** `accessibility_text` contains the note's visible text and `text_source` is "accessibility"

#### Scenario: Unresponsive app
- **WHEN** the focused app does not answer Accessibility queries
- **THEN** the frame is still stored within the walk's time budget with whatever text was collected

### Requirement: OCR fallback
When the Accessibility text is empty or thin, the system SHALL run on-device OCR on the screenshot region of the focused window. `text_source` SHALL be "ocr" when only OCR text is used and "hybrid" when both are combined.

#### Scenario: Terminal window
- **WHEN** a frame is captured of a terminal that exposes no Accessibility text
- **THEN** the frame's text comes from OCR and `text_source` is "ocr"

### Requirement: Canvas apps have thin text
Accessibility text SHALL be thin when the lowercased window title contains a canvas app (google docs, google sheets, google slides, google drawings, figma, excalidraw, miro, canva, tldraw) or the lowercased browser URL contains a canvas site (docs.google.com, sheets.google.com, slides.google.com, figma.com, excalidraw.com, miro.com, tldraw.com).

Screenpipe parity: `CANVAS_APP_PATTERNS` and `CANVAS_URL_PATTERNS` in `paired_capture.rs`.

#### Scenario: Canvas app
- **WHEN** a frame is captured of a Google Docs window whose Accessibility text is long
- **THEN** OCR runs on the window and `text_source` is "hybrid"

### Requirement: Thin Accessibility text
Accessibility text SHALL also be thin when it totals under 100 UTF-8 bytes, or when under 30% of its bytes come from elements outside the chrome roles: `AXButton`, `AXMenuItem`, `AXMenuBar`, `AXMenu`, `AXToolbar`, `AXTabGroup`, `AXTab`, `AXPopUpButton`, `AXCheckBox`, `AXRadioButton`, `AXDisclosureTriangle`, `AXSlider`, `AXIncrementor`, `AXComboBox`, `AXScrollBar`.

Screenpipe parity: as `a11y_content_is_thin`, applied only when there is Accessibility text.

#### Scenario: Toolbar-only text
- **WHEN** the window's Accessibility text is mostly button and menu labels
- **THEN** OCR runs on the window

### Requirement: Searchable text
Each stored frame SHALL set `full_text` to the final text (Accessibility, OCR, or combined) and SHALL be searchable by full-text query over its text, app name, window name, and URL.

#### Scenario: Full-text search
- **WHEN** a stored frame's text contains "quarterly revenue"
- **THEN** a full-text match query for "quarterly revenue" returns that frame

### Requirement: Screenshot output
Each stored frame SHALL have a JPEG screenshot at quality 80, scaled to at most 1920 pixels wide, referenced by `snapshot_path`. No image SHALL be written for a capture that is skipped by dedup.

#### Scenario: Stored frame has an image
- **WHEN** a frame is stored
- **THEN** the file at `snapshot_path` exists and is a JPEG no wider than 1920 pixels

### Requirement: Degraded capture without Screen Recording
If Screen Recording permission is missing, the system SHALL still store frames with Accessibility text, with `snapshot_path` null and no OCR.

#### Scenario: Screen Recording denied
- **WHEN** a capture is triggered without Screen Recording permission
- **THEN** a frame row is stored with `accessibility_text` and a null `snapshot_path`
