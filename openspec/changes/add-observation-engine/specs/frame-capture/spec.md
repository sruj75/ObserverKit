# Spec Delta

## Purpose

Captures what was on screen at meaningful moments — the focused window's text plus a screenshot of its display — as `frames` rows, driven by user activity instead of a fixed timer.

## ADDED Requirements

### Requirement: Capture triggers
The system SHALL capture frames in response to these triggers, recording the trigger name in `capture_trigger`: `app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `idle`, `manual`. A `key` event requests `key_press` and a `clipboard` event requests `clipboard`; `move` events request no capture.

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

### Requirement: Idle fallback
When no frame has been stored for 30 seconds while recording, the system SHALL request a capture with trigger `idle`.

#### Scenario: Reading without input
- **WHEN** the user reads a document for 65 seconds without any input
- **THEN** at least two frames with trigger "idle" are requested in that period

### Requirement: Capture rate limits
Captures SHALL be at least 200 ms apart. Soft checkpoints (`typing_pause`, `key_press`, `clipboard`) SHALL additionally be at least 1.5 seconds apart; a soft checkpoint arriving inside that floor SHALL be deferred until the floor passes, not dropped. `app_switch`, `window_focus`, `scroll_stop`, `idle`, and `manual` SHALL bypass the 200 ms debounce.

#### Scenario: Rapid clicks
- **WHEN** the user clicks five times within 150 ms
- **THEN** at most one frame is captured for those clicks

#### Scenario: Deferred typing checkpoint
- **WHEN** a typing pause occurs 0.5 seconds after a previous typing-pause frame
- **THEN** a capture with trigger "typing_pause" happens about 1 second later

### Requirement: Content dedup
The system SHALL compute a hash of each capture's window text and SHALL skip storing the frame when it equals the previous frame's hash, unless the trigger is `app_switch`, `window_focus`, `scroll_stop`, `idle`, or `manual`, or more than 30 seconds have passed since the last stored frame.

#### Scenario: Clicking without changing content
- **WHEN** the user clicks empty space and the window text is unchanged
- **THEN** no new frame row is stored

#### Scenario: App switch always stored
- **WHEN** the user switches away and back to an app with identical text
- **THEN** a frame is stored for each `app_switch`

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
When the Accessibility text is thin — under 100 characters, or under 30% coming from content (non-control) elements — the system SHALL run on-device OCR on the screenshot region of the focused window. `text_source` SHALL be "ocr" when only OCR text is used and "hybrid" when both are combined.

#### Scenario: Terminal window
- **WHEN** a frame is captured of a terminal that exposes no Accessibility text
- **THEN** the frame's text comes from OCR and `text_source` is "ocr"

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
