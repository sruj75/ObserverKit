# ObserverKit

A Swift library for macOS that records what the user does on their Mac into a local SQLite database: UI events (app switches, window focus, clicks, typing bursts, scrolls, clipboard) and frames (the focused window's text, plus a screenshot and OCR when needed). A host app links it, drives it through one small class, `Observer`, and reads the data with plain SQL.

Everything stays on the Mac. Nothing is sent over the network.

Requires macOS 14 or later and Swift 6 (Xcode 16 or later).

## Quick start

Add the package and depend on the `ObserverKit` product. Then:

```swift
let observer = try Observer()
observer.start()
await observer.shutdown()  // when the host app quits
```

`Observer()` opens or creates the database in `Observer.dataDirectory` and throws only when that fails. Missing permissions don't make it fail: the observer records whatever its permissions allow and picks up a grant within 3 s without a restart, except a Screen Recording grant that reports `needsRelaunch`.

## The door

`Observer` runs on the main actor. Besides it and its value types (`RecordingOptions`, `Permission`, `PermissionState`, `ObserverStatus`), nothing in the package is visible to the host app.

| Member | What it does |
|---|---|
| `Observer.dataDirectory` | `~/Library/Application Support/NeuroprodObserver`, the folder holding `db.sqlite` and the screenshots. Readable before any observer exists. |
| `init(dataDirectory:defaults:)` | Both default to the standard locations. Pass a temporary folder and a `UserDefaults(suiteName:)` to keep tests and development builds away from real data. |
| `start()` | Starts recording, unless the user paused before the last quit. A second call does nothing. |
| `shutdown()` | Removes the event tap and Accessibility observers, writes the open typing burst and scroll gesture, and flushes the database. Call it before the host app quits; calls after the first return at once. |
| `status` | `isPaused`, `options`, and a `PermissionState` for each `Permission`: `granted`, `notGranted`, `needsRelaunch` (Screen Recording only) or `unavailable` (the browser check only). |
| `onStatusChange` | Called on the main actor with the new status, only when it changed: after a pause or option change, and within 3 s of a permission being granted or revoked in System Settings. |
| `setPaused(_:)` | Stops or resumes recording at once. The unwritten typing burst and scroll gesture are discarded. Persisted. |
| `setRecordingOptions(_:)` | Sets all five options at once. Applies to activity after the call, without a restart. Persisted. |
| `requestPermission(_:)` | Returns at once and does nothing for a granted permission. See below. |

### Recording options

| `RecordingOptions` | Default | Without it |
|---|---|---|
| `typedText` | on | No `text` rows. Typing still triggers a frame when it pauses. |
| `keystrokes` | off | No `key` rows for keys that type no text (shortcuts, arrows, Escape, function keys). Return and Tab are part of the `text` burst. |
| `mouseMoves` | off | No `move` rows. |
| `clipboard` | on | No `clipboard` rows. A copy made while it is off is never recorded later. |
| `clipboardContent` | on | `clipboard` rows have no text, and the pasteboard string is never read. |

### Permissions

macOS grants these to the host app, not to the library.

| `Permission` | Used for | Without it | `requestPermission` |
|---|---|---|---|
| `accessibility` | app and window focus, click targets, window text | Nothing is recorded: no events and no frames. | The macOS prompt the first time, then the System Settings pane. |
| `inputMonitoring` | clicks, typing, keys, scrolls, mouse moves | Only focus and clipboard events, and every `clipboard` row comes from the 750 ms pasteboard poll (`clipboard_action` `changed`), since Cmd+C/X/V aren't seen. macOS also lets an Accessibility-trusted app listen to input, so it reads granted once the event tap can be created. | The same. |
| `screenRecording` | screenshots and OCR | Frames are stored with window text only: no screenshot, no OCR, and no `visual_change` frames. `needsRelaunch` means macOS granted it but it takes effect only after the host app relaunches. | The same. |
| `browserCheck` | asking Chrome-based browsers which of their windows are incognito | Private windows are still found by their title and `AXIdentifier`. `unavailable` while no Chrome-based browser is running. | Asks macOS for Automation permission for each running Chrome-based browser that hasn't granted it. A browser denied earlier shows no prompt, so the Automation pane opens. The observer never asks for Automation at any other time. |

### What the host app must include

- `NSAppleEventsUsageDescription` in its `Info.plist`, shown in the browser check's prompt.
- The `com.apple.security.automation.apple-events` entitlement when it is signed with the hardened runtime.
- No App Sandbox: the observer reads other apps through Accessibility.
- A stable bundle ID and signing team. macOS ties every grant to them, so with ad-hoc signing the user grants everything again after each build.
- A call to `shutdown()` when it quits, so the open typing burst is written and no input hooks remain. `shutdown()` is async: from `applicationShouldTerminate`, return `.terminateLater`, then call `NSApp.reply(toApplicationShouldTerminate: true)` after `await observer.shutdown()`.

### Settings

Pause and the recording options are stored in the host app's `UserDefaults` (or the `defaults` passed to `init`), as are the `askedPermission.*` keys that make a second permission request open System Settings instead of the prompt. The excluded-app list is read from the key `excludedApps` when the observer is created, and replaces the built-in list:

```sh
defaults write <host bundle id> excludedApps -array 1Password Bitwarden LastPass Dashlane KeePassXC "Keychain Access" "Credential Manager"
```

## Development

```sh
swift build
swift test                             # ObserverCoreTests and the ObserverKitTests interface tests; no permissions needed
swift run observer-probe observer      # the whole observer, headless
swift run observer-probe focus         # one adapter: system|input|focus|click|text|browser
```

`observer-probe` is a developer-only executable:

- `observer` runs the whole observer through its public door until Ctrl+C, recording to `Observer.dataDirectory`. It prints the status line on every change and reads commands from stdin: `status`, `pause`, `resume`, `<option> on|off` (`typedText`, `keystrokes`, `mouseMoves`, `clipboard`, `clipboardContent`) and `request <permission>`. Ctrl+C, SIGTERM and closing the terminal shut it down cleanly.
- `system`, `input`, `focus`, `click`, `text` and `browser` each run one macOS adapter and log what it sees.

Run from a terminal, macOS asks permissions for the terminal app, and settings go to the probe's own defaults domain.

## Data

```
~/Library/Application Support/NeuroprodObserver/
  db.sqlite                                   SQLite in WAL mode
  snapshots/YYYY-MM-DD/<epoch_ms>_m<display>.jpg   a JPEG per frame with a screenshot, by UTC day
```

Read the data through three SQL views: `activity_events`, `activity_frames` and `activity_frame_search`. They exist in every database an observer has opened. The tables behind them (`frames`, `ui_events`, `frames_fts`) are private and may change in any release.

- **Read-only.** Only ObserverKit writes `db.sqlite`. Other processes open it read-only, for example `sqlite3 -readonly`, and can query while the observer records.
- **Views only gain columns.** A later version may add columns at the end of a view. It never renames, removes, reorders or changes the meaning of one. Select columns by name.
- **Timestamps** are UTC ISO-8601 text with milliseconds, such as `2026-12-05T10:00:00.123Z`, so comparing them as strings orders them by time.

### `activity_events`

One row per event.

| Column | Meaning | Null |
|---|---|---|
| `id` | Increases in the order rows are written; never changes. | never |
| `occurred_at` | When the event happened. A typing burst carries its first keystroke's time, so this order can differ from `id` order. | never |
| `kind` | `click`, `move`, `scroll`, `key`, `text`, `app_switch`, `window_focus` or `clipboard`. | never |
| `app_name` | The app the event belongs to. For `app_switch`, the app switched to. | when unknown |
| `window_title` | Its window's title, cut to 200 bytes on `click` and `window_focus`. | on `app_switch`, and when unknown |
| `browser_url` | The URL of the browser window clicked in. Other events get theirs from the linked frame. | except on clicks in a browser |
| `text` | A `text` event's typed text, or a `clipboard` event's content (at most 1000 bytes). PII is redacted in both. | on other kinds, and on `clipboard` while `clipboardContent` is off |
| `clipboard_action` | `copy`, `cut`, `paste` (Cmd+C, X, V) or `changed` (a pasteboard change from no recognised shortcut). | except on `clipboard` |
| `mouse_button` | `left` or `right`. | except on `click` |
| `click_count` | 1 for a single click, 2 for a double click, and so on. | except on `click` |
| `x`, `y` | Screen position in points, global display coordinates with the origin at the top left of the main display. For `scroll`, where the gesture started. | except on `click`, `move` and `scroll` |
| `scroll_dx`, `scroll_dy` | The gesture's summed wheel deltas, in lines, as macOS reports them. | except on `scroll` |
| `key_code` | The macOS virtual key code. | except on `key` |
| `modifiers` | Bitmask: 1 shift, 2 control, 4 option, 8 command, 16 caps lock, 32 fn. | except on `click` and `key` |
| `element_role` | The Accessibility role (`AXButton`, `AXTextField`, ...) of the clicked element, or of the focused element on `app_switch` and `window_focus`. | when none was resolved |
| `element_name` | Its title, at most 200 bytes. `[password field]` for a password field. | when it has none |
| `element_value` | Its value with PII redacted, at most 500 bytes for clicks and 1000 for focus events. Never set for a password field. | when it has none |
| `element_description` | Its description, at most 200 bytes. | when it has none |
| `element_bounds` | JSON `{"height","width","x","y"}` in screen points. | when unknown |
| `element_ancestors` | JSON array of `{"role","name"}` for its containers, outermost first, at most 12. `name` may be missing. | when it has none |
| `frame_id` | The `activity_frames.id` showing the screen for this event: the frame captured for it, or, when the screen hadn't changed, the last stored frame. Only a frame of the same app and window title is linked, so `app_switch` rows are never linked. Filled in at most once, then never changes. | until a frame is linked, and when none is |
| `recording_session_id` | A UUID shared by every event of one recording session. A new session starts whenever an observer starts and whenever recording resumes after a pause, a screen lock, the screensaver or sleep. | never |

### `activity_frames`

One row per captured moment of the focused window. A frame row never changes after it appears.

| Column | Meaning | Null |
|---|---|---|
| `id` | Increases in the order rows are written; never changes. | never |
| `captured_at` | When the frame was captured. | never |
| `app_name`, `window_title`, `browser_url` | The focused app, its window's title, and the browser window's URL. | when unknown, or not a browser |
| `screen_text` | The window's text, from Accessibility, OCR or both. | when none was read |
| `text_source` | Where `screen_text` came from: `accessibility`, `ocr` or `hybrid` (both). | when there is no text |
| `screenshot_path` | Absolute path of the frame's JPEG. | when no screenshot was stored, as without Screen Recording |
| `trigger` | Why it was captured: `app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `visual_change`, `idle` or `manual`. | never |

### `activity_frame_search`

Full-text search over frames' `screen_text`: `frame_id`, `screen_text` and `rank`. Filter with `screen_text MATCH :query` ([FTS5 query syntax](https://sqlite.org/fts5.html#full_text_query_syntax)); a lower `rank` is a better match. Frames without screen text are not in it. Join `activity_frames` on `frame_id` for the rest of the frame, and filter app, title or URL there.

### When rows appear

- An event appears within about 1 s of being complete.
- A typing burst is complete once 300 ms pass without a keystroke, or when the app or window changes.
- A scroll gesture is complete after a 400 ms gap or 1 s of scrolling.
- A frame appears when it is stored. Events get their `frame_id` when their frame is stored, or shortly after when they are linked to an earlier, unchanged frame.

To follow new rows, poll by `id`: keep the highest `id` you have read and query `WHERE id > :last ORDER BY id`. Polling by `occurred_at` would miss a typing burst stamped before rows you already read.

### Example queries

```sh
DB=~/Library/Application\ Support/NeuroprodObserver/db.sqlite

# Events since local midnight, by kind
sqlite3 -readonly "$DB" "SELECT kind, COUNT(*) FROM activity_events
  WHERE occurred_at >= strftime('%Y-%m-%dT%H:%M:%fZ', 'now', 'localtime', 'start of day', 'utc')
  GROUP BY kind ORDER BY 2 DESC;"

# Recent typing
sqlite3 -readonly "$DB" "SELECT occurred_at, app_name, window_title, text FROM activity_events
  WHERE kind = 'text' ORDER BY id DESC LIMIT 20;"

# Recent clicks with the element and its ancestors
sqlite3 -readonly "$DB" "SELECT occurred_at, app_name, mouse_button, element_role, element_name, element_ancestors
  FROM activity_events WHERE kind = 'click' ORDER BY id DESC LIMIT 20;"

# Recent copies and pastes
sqlite3 -readonly "$DB" "SELECT occurred_at, app_name, clipboard_action, text FROM activity_events
  WHERE kind = 'clipboard' ORDER BY id DESC LIMIT 20;"

# Recent frames
sqlite3 -readonly "$DB" "SELECT captured_at, app_name, window_title, \"trigger\", text_source, screenshot_path
  FROM activity_frames ORDER BY id DESC LIMIT 20;"

# Full-text search over frames, best match first
sqlite3 -readonly "$DB" "SELECT f.captured_at, f.app_name, f.window_title FROM activity_frame_search s
  JOIN activity_frames f ON f.id = s.frame_id
  WHERE s.screen_text MATCH 'invoice' ORDER BY s.rank LIMIT 20;"

# Events with the frame captured for them
sqlite3 -readonly "$DB" "SELECT e.occurred_at, e.kind, e.app_name, f.\"trigger\", f.screenshot_path
  FROM activity_events e JOIN activity_frames f ON f.id = e.frame_id ORDER BY e.id DESC LIMIT 20;"

# Events written after the last one you read (here 1000)
sqlite3 -readonly "$DB" "SELECT id, occurred_at, kind, app_name FROM activity_events
  WHERE id > 1000 ORDER BY id;"
```

## Privacy

- **Local only.** Nothing leaves your Mac. There is no retention limit yet: the folder is `Observer.dataDirectory`; delete it to remove everything.
- **Pause, lock and sleep.** Nothing is recorded while paused, while the screen is locked, while the screensaver runs, or while the Mac sleeps.
- **Excluded apps** (by default 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Credential Manager, matched case-insensitively by part of the app name): no events of any kind and no frames while one is focused, no clicks on their windows, and their windows are left out of screenshots even when visible but unfocused.
- **Private browsing windows:** no clicks and no frames. A window is private when its title has a private-browsing marker in English or one of many other languages, when its `AXIdentifier` contains "incognito" or "private" (frames), or when a Chrome-based browser you allowed reports it incognito (frames). Private windows found by title or by the browser's answer are also left out of screenshots while they are visible but unfocused. Focus, typing, scroll and clipboard events in those windows are still recorded, with redaction.
- **Password fields:** a clicked or focused password field is stored as role and bounds with `element_name` "[password field]" and no value. Password contents never appear in frame text. macOS Secure Input (password prompts, Terminal's Secure Keyboard Entry) keeps keystrokes from the app entirely.
- **Redaction:** typed text, clipboard text, element values and ancestor names pass through PII patterns before storage. Emails become `[EMAIL]`, and cards, phone numbers, SSNs, IP addresses, JWTs, private keys, connection strings, credentials in URLs and known API tokens become their tags. After a password keyword, the value becomes `[PASSWORD]`.
- **Typed text and clipboard** are on by default. The host app turns them off with `setRecordingOptions(_:)`.
- **The host app:** clicks on it are never recorded, no frame is stored while it is focused, and its windows are left out of screenshots. Its focus, typing, scroll and clipboard events are still recorded, so time spent in it shows up.
