# Neuroprod Observer

A macOS menu bar app that records what you do on your Mac into a local SQLite database: UI events (app switches, window focus, clicks, typing bursts, scrolls, clipboard) and frames (the focused window's text, plus a screenshot and OCR when needed). It follows the capture engine of [screenpipe](https://github.com/mediar-ai/screenpipe) and uses its `frames` and `ui_events` schema.

Everything stays on your Mac. Nothing is sent over the network.

Requires macOS 14 or later and Swift 6 (Xcode 16 or later).

## Build

```sh
./scripts/build-app.sh
open "build/Neuroprod Observer.app"
```

The script builds a release binary, assembles `build/Neuroprod Observer.app`, and signs it with hardened runtime. It signs with `$SIGN_IDENTITY` if set, else with the first "Developer ID Application" or "Apple Development" identity in your keychain, else ad-hoc. It prints which one it used. macOS ties permission grants to the signature: with a real identity they survive rebuilds, and with ad-hoc signing you grant them again after every build.

The app has no Dock icon and no window. Look for its icon in the menu bar.

For development:

```sh
swift build
swift test                                    # ObserverCore tests; needs no permissions
swift run NeuroprodObserver                   # the menu bar app, without a bundle
swift run NeuroprodObserver --probe focus     # one adapter: system|input|focus|click|text|browser
```

Without a bundle, macOS asks permissions for the terminal app that runs it, and settings are stored under the `NeuroprodObserver` defaults domain instead of `com.neuroprod.observer`.

## Permissions

The menu lists each permission. Choose a row that isn't granted to see macOS's prompt, or the System Settings pane if you were already asked. The menu picks up a new grant within a few seconds, and recording starts without a restart.

| Permission | Used for | Without it |
|---|---|---|
| Accessibility | app and window focus, click targets, window text | Nothing is recorded. Recording starts within 3 s of the grant. |
| Input Monitoring | clicks, typing, keys, scrolls, mouse moves | macOS also lets an app with Accessibility listen to input, so the row shows granted once Accessibility is. Without either, nothing is recorded. |
| Screen Recording | screenshots and OCR | Frames are stored with window text only: `snapshot_path` is null. |
| Automation (optional) | asking Chrome-based browsers which windows are incognito | Private windows are still found by title and `AXIdentifier`. |

If a Screen Recording grant doesn't take effect until restart, its row reads "Relaunch to Apply".

Automation is off until you choose **Private-window check for Chrome-based browsers — Allow…** with the browser running. This is the only place the app asks for it.

## Menu

- The icon shows recording, paused, or a permission missing.
- **Today:** frames and UI events stored since local midnight.
- **Pause Recording / Resume Recording:** stops recording at once and discards unwritten typing. The paused state persists across restarts.
- **Record Typed Text:** turns `text` rows on or off.
- **Open Data Folder** and **Quit**. Quit writes the open typing burst and removes the event tap before it exits.

Other settings are changed with `defaults write` and take effect at the next launch (screenpipe's defaults shown):

```sh
defaults write com.neuroprod.observer captureKeystrokes -bool false       # key rows for shortcuts
defaults write com.neuroprod.observer captureMouseMove -bool false        # move rows
defaults write com.neuroprod.observer captureClipboard -bool true         # clipboard rows
defaults write com.neuroprod.observer captureClipboardContent -bool true  # clipboard text_content
defaults write com.neuroprod.observer excludedApps -array 1Password Bitwarden LastPass Dashlane KeePassXC "Keychain Access" "Credential Manager"
```

## Data

```
~/Library/Application Support/NeuroprodObserver/
  db.sqlite                                   SQLite in WAL mode
  snapshots/YYYY-MM-DD/<epoch_ms>_m<display>.jpg   a JPEG per frame with a screenshot, by UTC day
```

The database can be read with `sqlite3` while the app records. Timestamps are UTC text such as `2026-12-05T10:00:00.123Z`, so string comparison sorts by time.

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

- **Local only.** Nothing leaves your Mac. There is no retention limit yet: use Open Data Folder to see the size, and delete the folder to remove everything.
- **Pause, lock and sleep.** Nothing is recorded while paused, while the screen is locked, while the screensaver runs, or while the Mac sleeps.
- **Excluded apps** (by default 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Credential Manager, matched case-insensitively by part of the app name): no events of any kind and no frames while one is focused, no clicks on their windows, and their windows are left out of screenshots even when visible but unfocused.
- **Private browsing windows:** no clicks and no frames. A window is private when its title has a private-browsing marker in any of screenpipe's languages, when its `AXIdentifier` contains "incognito" or "private" (frames), or when a Chrome-based browser you allowed reports it incognito (frames). Private windows found by title or by the browser's answer are also left out of screenshots while they are visible but unfocused. As in screenpipe, focus, typing, scroll and clipboard events in those windows are still recorded, with redaction.
- **Password fields:** a clicked or focused password field is stored as role and bounds with `element_name` "[password field]" and no value. Password contents never appear in frame text. macOS Secure Input (password prompts, Terminal's Secure Keyboard Entry) keeps keystrokes from the app entirely.
- **Redaction:** typed text, clipboard text, element values and ancestor names pass through screenpipe's PII patterns before storage. Emails become `[EMAIL]`, and cards, phone numbers, SSNs, IP addresses, JWTs, private keys, connection strings, credentials in URLs and known API tokens become their tags. After a password keyword, the value becomes `[PASSWORD]`.
- **Typed text and clipboard** are on by default, as in screenpipe. Turn typed text off from the menu, and clipboard recording or clipboard content off with `defaults write`.
- **The app itself:** clicks on its own menu are never recorded, and its UI is never in screenshots.
