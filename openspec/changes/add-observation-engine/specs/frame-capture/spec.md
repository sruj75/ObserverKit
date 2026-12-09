# Spec Delta

## Purpose

Captures what was on screen at meaningful moments — the focused window's text plus a screenshot of its display — as `frames` rows, driven by user activity instead of a fixed timer.

## ADDED Requirements

### Requirement: Capture triggers
The system SHALL capture frames in response to these triggers, recording the trigger name in `capture_trigger`: `app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `idle`, `manual`. A `key` event requests `key_press` and a `clipboard` event requests `clipboard`; `move` events request no capture.

Screenpipe parity: names as `CaptureTrigger::as_str` in `event_driven_capture.rs`; its `visual_change` trigger is not part of v1.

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
Triggers that arrive together SHALL be merged into one request that takes the latest checkpoint trigger (any trigger except `click`), or the latest trigger when none is a checkpoint, and links every event that requested any of them.

Screenpipe parity: as `reduce_drained_triggers` in `event_driven_capture.rs`.

#### Scenario: Copy followed by a click
- **WHEN** a `clipboard` trigger and a `click` trigger arrive together
- **THEN** one capture with trigger "clipboard" is requested and both events are linked to its frame

### Requirement: Idle fallback
When no capture has been attempted for 30 seconds while recording, the system SHALL request a capture with trigger `idle`. Every attempt counts, including one skipped by dedup and one that failed.

Screenpipe parity: as `needs_idle_capture`, with `mark_captured` after every attempt.

#### Scenario: Reading without input
- **WHEN** the user reads a document for 65 seconds without any input
- **THEN** at least two frames with trigger "idle" are requested in that period

### Requirement: Capture rate limits
Captures SHALL be at least 200 ms apart. Hard checkpoints (`app_switch`, `window_focus`, `scroll_stop`, `idle`, `manual`) and soft checkpoints past their floor SHALL bypass this debounce. A `click` inside the debounce SHALL NOT be captured; its events are linked to the last stored frame.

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
- **THEN** the "app_switch" capture happens at once, the copy's event is linked to its frame, and no separate "clipboard" capture follows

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
