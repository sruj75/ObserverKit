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
| `inputMonitoring` | clicks, typing, keys, scrolls, mouse moves | Only focus and clipboard events, and every `clipboard` row comes from the 750 ms pasteboard poll (operation `p`), since Cmd+C/X/V aren't seen. macOS also lets an Accessibility-trusted app listen to input, so it reads granted once the event tap can be created. | The same. |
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

The database can be read with `sqlite3` while the observer records. Timestamps are UTC text such as `2026-12-05T10:00:00.123Z`, so string comparison sorts by time.

### Schema

- **`frames`**: one row per captured moment of the focused window: `timestamp`, `device_name` (`monitor_<id>`), `app_name`, `window_name`, `browser_url`, `capture_trigger` (`app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `visual_change`, `idle`, `manual`), `accessibility_text` (window text from Accessibility), `full_text` (the searchable text), `text_source` (`accessibility`, `ocr`, `hybrid`, or null when there is no text), `focused`, `snapshot_path` (null without Screen Recording), `content_hash`.
- **`frames_fts`**: an FTS5 index over `full_text`, `app_name`, `window_name` and `browser_url`, kept in sync by triggers.
- **`ui_events`**: one row per event: `timestamp`, `session_id` (new on each launch and whenever recording resumes after a pause, lock or sleep), `relative_ms`, `event_type` (`click`, `move`, `scroll`, `key`, `text`, `app_switch`, `window_focus`, `clipboard`), position and deltas, `button`, `click_count`, `key_code`, `modifiers` (bitmask: 1 shift, 2 ctrl, 4 option, 8 cmd, 16 caps lock, 32 fn; for clipboard the operation `c`, `x`, `v` or `p` as ASCII), `text_content`, `text_length`, `app_name`, `app_pid`, `window_title`, `browser_url`, the element (`element_role`, `element_name`, `element_value`, `element_description`, `element_bounds` and `element_ancestors` as JSON), and `frame_id`, the frame captured for the event.

### Example queries

```sh
DB=~/Library/Application\ Support/NeuroprodObserver/db.sqlite

# Events since local midnight, by type
sqlite3 "$DB" "SELECT event_type, COUNT(*) FROM ui_events
  WHERE timestamp >= strftime('%Y-%m-%dT%H:%M:%fZ', 'now', 'localtime', 'start of day', 'utc')
  GROUP BY event_type ORDER BY 2 DESC;"

# Recent typing
sqlite3 "$DB" "SELECT timestamp, app_name, window_title, text_content FROM ui_events
  WHERE event_type = 'text' ORDER BY id DESC LIMIT 20;"

# Recent clicks with the element and its ancestors
sqlite3 "$DB" "SELECT timestamp, app_name, element_role, element_name, element_ancestors FROM ui_events
  WHERE event_type = 'click' ORDER BY id DESC LIMIT 20;"

# Recent frames
sqlite3 "$DB" "SELECT timestamp, app_name, window_name, capture_trigger, text_source, snapshot_path FROM frames
  ORDER BY id DESC LIMIT 20;"

# Full-text search over frames
sqlite3 "$DB" "SELECT f.timestamp, f.app_name, f.window_name FROM frames_fts
  JOIN frames f ON f.id = frames_fts.rowid
  WHERE frames_fts MATCH 'invoice' ORDER BY f.timestamp DESC LIMIT 20;"

# Events with the frame captured for them
sqlite3 "$DB" "SELECT e.timestamp, e.event_type, e.app_name, f.capture_trigger, f.snapshot_path FROM ui_events e
  JOIN frames f ON f.id = e.frame_id ORDER BY e.id DESC LIMIT 20;"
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
