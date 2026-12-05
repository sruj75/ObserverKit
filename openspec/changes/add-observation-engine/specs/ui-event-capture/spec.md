# Spec Delta

## Purpose

Turns the user's raw input and focus changes into semantic UI events — what they clicked, typed, scrolled, and which app and window they were in — stored as `ui_events` rows.

## ADDED Requirements

### Requirement: Event types
The system SHALL record user activity as UI events whose `event_type` is one of `click`, `text`, `scroll`, `app_switch`, `window_focus`. It SHALL NOT record `move`, `key`, or `clipboard` events in v1.

#### Scenario: Only supported types are stored
- **WHEN** the user moves the mouse, presses a Cmd shortcut, and copies text
- **THEN** no `move`, `key`, or `clipboard` rows are written

### Requirement: Event context
Every UI event SHALL carry a UTC timestamp, the app name and pid, and the window title of the app the event was attributed to, plus the browser URL when the window belongs to a supported browser and the URL is readable.

#### Scenario: Context on a typed burst in Safari
- **WHEN** the user types into a page in Safari
- **THEN** the `text` row has `app_name` "Safari", the window title, and the page URL in `browser_url`

### Requirement: App switch events
The system SHALL emit one `app_switch` event each time the frontmost application changes, storing the new app's name in `text_content` and its pid in `app_pid`.

#### Scenario: Switching apps
- **WHEN** the user activates Mail while Safari was frontmost
- **THEN** one `app_switch` row is written with `text_content` "Mail"

#### Scenario: Re-activating the same app
- **WHEN** the frontmost app is re-activated without changing
- **THEN** no `app_switch` row is written

### Requirement: Window focus events
The system SHALL emit a `window_focus` event when the focused window or its title changes within the frontmost app, storing the title (truncated to 200 characters) in `text_content` and `window_title`.

#### Scenario: Switching tabs changes the title
- **WHEN** the user switches browser tabs and the window title changes
- **THEN** one `window_focus` row is written with the new title

### Requirement: Click attribution
The system SHALL record each mouse-down as a `click` event with screen coordinates, button (0 left, 1 right, 2 middle), click count, and modifier bits, attributed to the Accessibility element under the pointer: its role, name, value (text inputs only), description, and bounds.

#### Scenario: Clicking a labeled button
- **WHEN** the user left-clicks the "Send" button in Mail
- **THEN** a `click` row is written with `button` 0, `element_role` "AXButton", `element_name` "Send", and `app_name` "Mail"

#### Scenario: Click on a different app than the focused one
- **WHEN** the user clicks into a background window of another app
- **THEN** the click is attributed to the app owning the clicked element, not the previously focused app

### Requirement: Click element naming
The element name SHALL be the first non-empty value of the element's title, description, value (buttons, links, menu items only), or role description. Name and description SHALL be truncated to 200 characters and value to 500 characters.

#### Scenario: Icon button without a title
- **WHEN** the user clicks a toolbar button that has no title but has the description "Compose"
- **THEN** `element_name` is "Compose"

### Requirement: Unattributable clicks are dropped
A click SHALL be dropped when its element cannot be resolved within 2 seconds, when the element's process differs from the click's target process, or when it targets the observer app itself.

#### Scenario: Clicking the observer's own menu
- **WHEN** the user clicks the Neuroprod Observer menu bar item
- **THEN** no `click` row is written

### Requirement: Typing bursts
When typed-text recording is enabled, the system SHALL aggregate keystrokes into one `text` event per burst, with the typed characters in `text_content` and their count in `text_length`. Backspace SHALL remove the last buffered character.

#### Scenario: Typing a word with a correction
- **WHEN** the user types "helo", presses Backspace, types "lo", then pauses
- **THEN** one `text` row is written with `text_content` "hello" and `text_length` 5

### Requirement: Typing burst boundaries
A typing burst SHALL end after 300 ms without a keystroke, or when the app or window changes; the burst SHALL keep the app and window that were focused when it began. Keystrokes with Command or Control held SHALL NOT be added to text.

#### Scenario: Switching windows mid-typing
- **WHEN** the user types "abc" in one window, switches windows, and types "def"
- **THEN** two `text` rows are written, "abc" attributed to the first window and "def" to the second

#### Scenario: Shortcut is not text
- **WHEN** the user presses Cmd+S while typing
- **THEN** "s" does not appear in any `text_content`

### Requirement: Scroll gestures
The system SHALL emit one `scroll` event per gesture with the starting pointer position and the summed `delta_x` and `delta_y`. A gesture SHALL end after 400 ms without scroll input, after 1 second of continuous scrolling, or when the target app or window changes.

#### Scenario: A single trackpad flick
- **WHEN** the user flicks the trackpad producing 30 scroll ticks within 300 ms, then stops
- **THEN** exactly one `scroll` row is written whose deltas equal the sum of the ticks

#### Scenario: Long continuous scroll
- **WHEN** the user scrolls continuously for 2.5 seconds
- **THEN** three `scroll` rows are written

### Requirement: Modifier encoding
Modifier keys SHALL be stored in `modifiers` as a bitmask using screenpipe's encoding: 1 shift, 2 control, 4 option, 8 command, 16 caps lock, 32 fn.

#### Scenario: Cmd+Shift click
- **WHEN** the user clicks while holding Command and Shift
- **THEN** the `click` row has `modifiers` 9

### Requirement: Session grouping
Every UI event SHALL carry a `session_id` identifying the current recording session and a `relative_ms` offset from that session's start. A new session SHALL start each time recording starts or resumes.

#### Scenario: Resume after pause
- **WHEN** the user pauses and later resumes recording
- **THEN** events after the resume carry a different `session_id` than events before the pause

### Requirement: Events link to frames
When a UI event triggers a frame capture that is stored, the event's `frame_id` SHALL be set to that frame's id.

#### Scenario: Click that produces a frame
- **WHEN** a click triggers a frame that is stored as frame 42
- **THEN** the `click` row's `frame_id` is 42
