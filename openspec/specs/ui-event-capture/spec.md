# ui-event-capture Specification

## Purpose

Turns the user's raw input, focus changes and clipboard activity into semantic UI events — what they clicked, typed, scrolled, copied, and which app and window they were in — stored as `ui_events` rows with the same meaning screenpipe gives them.

## Requirements

### Requirement: Event types
The system SHALL record user activity as UI events whose `event_type` is one of `click`, `move`, `scroll`, `key`, `text`, `app_switch`, `window_focus`, `clipboard`. `key` and `move` events SHALL be off by default and recorded only when enabled by the user.

#### Scenario: Default event types
- **WHEN** the user moves the mouse and presses Cmd+Tab with default settings
- **THEN** no `move` or `key` rows are written

#### Scenario: Opt-in event types
- **WHEN** the user enables key and mouse-move recording, then presses Cmd+Tab and moves the mouse 50 px
- **THEN** a `key` row and at least one `move` row are written

### Requirement: Event context
Every UI event SHALL carry a UTC timestamp, a `session_id` and `relative_ms`, and the app name and window title the event was attributed to when known. `app_pid` SHALL be stored only for `app_switch` events. `browser_url` SHALL be stored only for `click` events, as the URL of the clicked browser window when it is readable.

#### Scenario: Context on a click in Safari
- **WHEN** the user clicks a link on a page in Safari
- **THEN** the `click` row has `app_name` "Safari", the window title, and the page URL in `browser_url`

#### Scenario: Context on a typed burst
- **WHEN** the user types into a page in Safari
- **THEN** the `text` row has `app_name` "Safari" and the window title, and null `browser_url` and `app_pid`

### Requirement: Text truncation
Wherever this spec truncates text to N bytes, the system SHALL keep the text unchanged when its UTF-8 encoding is at most N bytes; otherwise it SHALL keep the longest prefix of at most N−3 bytes that ends on a character boundary and append `...`.

#### Scenario: Truncating a long name
- **WHEN** the 11-byte name "hello world" is truncated to 8 bytes
- **THEN** the stored value is "hello..."

### Requirement: Text length
`text_length` SHALL be the UTF-8 byte length of `text_content` for every row that has `text_content`, and null otherwise.

#### Scenario: Accented text
- **WHEN** a `text` row stores "héllo"
- **THEN** its `text_length` is 6

#### Scenario: App switch length
- **WHEN** an `app_switch` row stores `text_content` "Mail"
- **THEN** its `text_length` is 4

### Requirement: App switch events
The system SHALL emit one `app_switch` event each time the focused application changes, storing the new app's name in `app_name` and `text_content`, its pid in `app_pid`, and no window title.

#### Scenario: Switching apps
- **WHEN** the user activates Mail while Safari was frontmost
- **THEN** one `app_switch` row is written with `text_content` "Mail"

#### Scenario: Re-activating the same app
- **WHEN** the frontmost app is re-activated without changing
- **THEN** no `app_switch` row is written

### Requirement: Window focus events
The system SHALL emit a `window_focus` event when the focused app changes or the focused window's title changes, storing the app name in `app_name`, the title truncated to 200 bytes in `window_title`, and the title (or the app name when there is no title) in `text_content`.

#### Scenario: Switching tabs changes the title
- **WHEN** the user switches browser tabs and the window title changes
- **THEN** one `window_focus` row is written with the new title

#### Scenario: Window without a title
- **WHEN** the user switches to an app whose focused window has no title
- **THEN** the `window_focus` row has `text_content` equal to the app name

### Requirement: Focused element context
`app_switch` and `window_focus` events SHALL carry the focused element's context when it can be read: its role, name (title, description, or role description), bounds, and a value only for text fields, text areas, combo boxes, search fields and text inputs, truncated to 1000 bytes.

#### Scenario: Switching to a compose window
- **WHEN** the user switches to Mail with the To: field focused
- **THEN** the `app_switch` row has `element_role` "AXTextField"

### Requirement: Click attribution
The system SHALL record each left or right mouse-down as a `click` event with screen coordinates, button (0 left, 1 right), click count, and modifier bits, attributed to the app and window owning the Accessibility element under the pointer, with the window title truncated to 200 bytes, and the element's role, name, value (text fields, text areas and combo boxes only), description, bounds, and ancestors.

#### Scenario: Clicking a labeled button
- **WHEN** the user left-clicks the "Send" button in Mail
- **THEN** a `click` row is written with `button` 0, `element_role` "AXButton", `element_name` "Send", and `app_name` "Mail"

#### Scenario: Click on a different app than the focused one
- **WHEN** the user clicks into a background window of another app
- **THEN** the click is attributed to the app owning the clicked element, not the previously focused app

### Requirement: Unlabeled click targets
When the element under the pointer has no name, the system SHALL search up to 5 levels of its descendants (at most 96 elements, entering only those whose bounds contain the pointer) for a labeled element, preferring the deepest match and then the smallest, and SHALL attribute the click to that element's role, name and bounds.

#### Scenario: Click on a web button inside a group
- **WHEN** the hit-test returns an unnamed `AXGroup` that contains an `AXButton` named "Continue" under the pointer
- **THEN** the `click` row has `element_role` "AXButton" and `element_name` "Continue"

### Requirement: Click element naming
The element name SHALL be the first non-empty value of the element's title, description, value (buttons, links, menu items only), or role description. Name and description SHALL be truncated to 200 bytes and value to 500 bytes.

#### Scenario: Icon button without a title
- **WHEN** the user clicks a toolbar button that has no title but has the description "Compose"
- **THEN** `element_name` is "Compose"

### Requirement: Element ancestors
A click's `element_ancestors` SHALL be a JSON array of the element's containers from the window down, each `{"role": …, "name": …}`, collected by walking up from the element for at most 12 levels and stopping at the window. A name SHALL be the container's title or description, trimmed and limited to 80 characters, and omitted when empty. When there are more than 12 levels, the middle of the chain SHALL be dropped, keeping the 6 levels nearest the window and the 6 nearest the element.

#### Scenario: Button inside a toolbar
- **WHEN** the user clicks a button inside the toolbar of the window "Inbox"
- **THEN** the first entry of `element_ancestors` has `role` "AXWindow" and `name` "Inbox", and an entry with `role` "AXToolbar" follows

### Requirement: Unattributable clicks are dropped
A click SHALL be dropped when it is in the top 30 points of the screen (menu bar), the app name is unknown, the element can't be resolved within 2 s, the element's process differs from the click's target, it targets the observer, or the window's title (`AXTitle`, else `AXDescription`) is missing or blank.

Screenpipe parity: same drops as `validate_click_preflight` and `validate_click_window_title`.

#### Scenario: Clicking the observer's own menu
- **WHEN** the user clicks the Neuroprod Observer menu bar item
- **THEN** no `click` row is written

#### Scenario: Clicking a menu bar menu
- **WHEN** the user clicks a menu in the menu bar, which belongs to no window
- **THEN** no `click` row is written

### Requirement: Typing bursts
When typed-text recording is enabled, the system SHALL aggregate keystrokes into one `text` event per burst, with the typed characters in `text_content`. Backspace SHALL remove the last buffered character.

#### Scenario: Typing a word with a correction
- **WHEN** the user types "helo", presses Backspace, types "lo", then pauses
- **THEN** one `text` row is written with `text_content` "hello" and `text_length` 5

### Requirement: Typing burst boundaries
A typing burst SHALL end after 300 ms without a keystroke, or when the app name or window title changes; the burst SHALL keep the app and window that were focused when it began. Keystrokes with Command or Control held SHALL NOT be added to text.

#### Scenario: Switching windows mid-typing
- **WHEN** the user types "abc" in one window, switches windows, and types "def"
- **THEN** two `text` rows are written, "abc" attributed to the first window and "def" to the second

#### Scenario: Shortcut is not text
- **WHEN** the user presses Cmd+S while typing
- **THEN** "s" does not appear in any `text_content`

### Requirement: Key events
When key recording is enabled, the system SHALL record a `key` event with `key_code` and `modifiers` for each key-down that is not added to typed text: keystrokes with Command or Control held, and keys that produce no text.

#### Scenario: Recording a shortcut
- **WHEN** key recording is enabled and the user presses Cmd+S
- **THEN** a `key` row is written with `key_code` 1 and `modifiers` 8

### Requirement: Mouse move events
When mouse-move recording is enabled, the system SHALL record a `move` event with the pointer position for mouse movement and drags, only when the pointer is at least 5 points from the last recorded position.

#### Scenario: Small jitter
- **WHEN** mouse-move recording is enabled and the pointer moves 3 points
- **THEN** no `move` row is written for that movement

### Requirement: Scroll gestures
The system SHALL emit one `scroll` event per gesture with the starting pointer position and the summed `delta_x` and `delta_y`, each limited to the 16-bit range −32768…32767. Ticks without movement SHALL be ignored. A gesture SHALL end after 400 ms without scroll input, after 1 second of continuous scrolling, or when the target process, app name, or window title changes. A gesture over a window of an app other than the focused one SHALL be stored without app name or window title.

#### Scenario: A single trackpad flick
- **WHEN** the user flicks the trackpad producing 30 scroll ticks within 300 ms, then stops
- **THEN** exactly one `scroll` row is written whose deltas equal the sum of the ticks

#### Scenario: Long continuous scroll
- **WHEN** the user scrolls continuously for 2.5 seconds
- **THEN** three `scroll` rows are written

#### Scenario: Scrolling a background window
- **WHEN** the user scrolls a Finder window under the pointer while Safari is focused
- **THEN** the `scroll` row has null `app_name` and `window_title`

### Requirement: Clipboard events
When clipboard recording is enabled (the default), the system SHALL record a `clipboard` event for Cmd+C, Cmd+X and Cmd+V (without Control), and for pasteboard changes detected by polling every 750 ms. It SHALL store the operation's ASCII code in `modifiers` (`c` copy, `x` cut, `v` paste, `p` polled change) and the pasteboard text, truncated to 1000 bytes, in `text_content`, omitting the text when clipboard-content recording is off.

#### Scenario: Copying text
- **WHEN** the user selects "hello" and presses Cmd+C
- **THEN** one `clipboard` row is written with `modifiers` 99 and `text_content` "hello"

### Requirement: Clipboard focus check
A `clipboard` event SHALL be recorded only if the focused app passes the privacy rules both before the pasteboard is read and after the read, with the same focus throughout; otherwise it SHALL be dropped.

Screenpipe parity: same as screenpipe's `with_allowed_focus`.

#### Scenario: Focus moves into an excluded app during the read
- **WHEN** the user presses Cmd+C in Notes and 1Password becomes focused before the delayed pasteboard read finishes
- **THEN** no `clipboard` row is written for that copy

### Requirement: Clipboard deduplication
A copy, cut or polled change SHALL NOT be recorded twice for the same pasteboard change; pastes SHALL always be recorded. Pasteboard content present before recording started SHALL NOT be recorded.

#### Scenario: Copy seen by both the shortcut and the poller
- **WHEN** the user presses Cmd+C and the 750 ms poll then observes the same pasteboard change
- **THEN** only one `clipboard` row is written for that change

#### Scenario: Pasting twice
- **WHEN** the user presses Cmd+V twice without copying in between
- **THEN** two `clipboard` rows with `modifiers` 118 are written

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
