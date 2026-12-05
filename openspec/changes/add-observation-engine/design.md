# Design

## Context

The repository is empty apart from OpenSpec scaffolding, so this change sets the project's structure. See proposal.md for motivation and the specs for required behavior.

The reference design is screenpipe's macOS capture engine: `crates/screenpipe-a11y` (input and Accessibility), `crates/screenpipe-engine/src/event_driven_capture.rs` (trigger loop), `crates/screenpipe-capture/src/paired_capture.rs` (screenshot + text pairing), and `crates/screenpipe-db` (schema). Research notes with file references are in `.context/screenpipe-research.md` (workspace-local, not committed). We copy its behavior and names, not its code.

Toolchain on the development machine: Swift 6.2, Xcode 26, macOS 26; no xcodegen or Tuist; a Developer ID signing identity is available in the keychain.

## Goals / Non-Goals

**Goals:**
- A pipeline shaped like screenpipe's, so later work can port its features one at a time: input → semantic events → triggers → paired capture → batched writes.
- Keep the decision logic (aggregation, debounce, dedup, privacy rules, schema) in plain Swift with no system calls, so `swift test` covers it without any macOS permissions.
- Keep every system API behind a small adapter, so adapters can be swapped or improved without touching logic.

**Non-Goals:**
- Matching screenpipe's performance work in v1: persistent capture streams, Warm/Cold monitor states, retained AX trees, power profiles.
- An `elements` table, `accessibility_tree_json`, `simhash`, or `ancestors`. These can be added later as new columns or tables.
- A settings window. The excluded-app list is editable with `defaults write` only.

## Decisions

### 1. Package layout: three targets in one Swift package

```
Package.swift                      (swift-tools 6.0, macOS 14+)
Sources/
  ObserverCore/        pure logic + storage; no AppKit/AX/CG/SCK imports
    Model/             UIEvent, Frame, CaptureTrigger, ElementContext, Modifiers
    Aggregation/       TextBuffer, ScrollBuffer
    Capture/           CaptureScheduler, ContentHash, TextQuality (thin-text rule)
    Privacy/           PrivacyPolicy (excluded apps, private titles, password fields)
    Storage/           AppDatabase (GRDB, migrations), EventWriter, SnapshotStore
  ObserverMac/         system adapters
    InputTap           CGEventTap on a dedicated thread
    FocusTracker       NSWorkspace + AXObserver → app/window changes
    ClickAttributor    AX hit-test → ElementContext
    WindowTextReader   bounded AX tree walk of the focused window
    ScreenCapturer     ScreenCaptureKit screenshot of one display
    TextRecognizer     Vision OCR
    SystemState        lock/sleep/screensaver, Secure Input, permissions
  NeuroprodObserver/   executable: AppDelegate, MenuBarController, Recorder (wiring)
Tests/ObserverCoreTests/
scripts/build-app.sh   build, assemble .app, sign
Resources/Info.plist
```

Rationale: `ObserverCore` is where bugs would be costly (privacy rules, dedup, schema), and it is the part we can test without permissions. Alternatives: a single target was rejected because the tests would have to link AppKit and SCK and the boundary would blur. A hand-made Xcode project was rejected because there is no generator here, and `.pbxproj` files are hard to review.

### 2. Data flow and threading

```
InputTap thread (CFRunLoop)          main thread                     "ax" serial queue
  CGEvent → RawInput ──┐        FocusTracker (NSWorkspace+AXObserver)    ClickAttributor
                       ▼               │                                WindowTextReader
                 Recorder (actor) ◄────┘
                   ├ PrivacyPolicy gate + recording gate
                   ├ TextBuffer / ScrollBuffer (timers: 300 ms / 400 ms / 1 s)
                   ├ UIEvent ──────────────► EventWriter (actor, GRDB DatabasePool)
                   └ CaptureTrigger ──► CaptureEngine (actor)
                                          ├ CaptureScheduler.decide(trigger, now)
                                          ├ WindowTextReader (ax queue) → text, hash
                                          ├ ScreenCapturer (SCK async) → CGImage
                                          ├ TextRecognizer if thin
                                          └ EventWriter.insertFrame(...)
```

- **Tap callback:** it only copies fields out of the `CGEvent` (type, location, button, click count, flags, target pid, unicode string, keycode, scroll deltas) into a `RawInput` value and hands it to `Recorder`. It never makes AX calls, which matches screenpipe. On `tapDisabledByTimeout` or `tapDisabledByUserInput` it re-enables the tap.
- **One serial "ax" queue:** all AX hit-tests and tree walks run there. This is the equivalent of screenpipe's global `AX_QUERY_LOCK`, which exists because concurrent AX queries can crash. Every element gets a 0.1 s messaging timeout via `AXUIElementSetMessagingTimeout`, and the system-wide element gets 1 s.
- **`Recorder` actor:** it owns session state, the aggregation buffers, and the recording gate. Timers are `Task.sleep`-based tasks that are cancelled and re-armed. Clocks are injected so the logic stays testable.
- **Concurrency mode:** Swift 6 language mode. C callbacks such as the tap and `AXObserver` use a small `@unchecked Sendable` box that holds a weak reference to the owner. If strict checking blocks progress in `ObserverMac`, that target alone may drop to the Swift 5 mode.

### 3. Turning raw input into events (screenpipe's rules)

- **Typing:**
  - Characters come from the event's unicode string (`CGEvent.keyboardGetUnicodeString`), so keyboard layouts are already handled. We don't use `UCKeyTranslate` or TIS calls, which screenpipe notes must stay off the tap thread.
  - Backspace (keycode 51) pops the last character. Return becomes `\n` and Tab becomes `\t`.
  - Other control characters and the function-key range (U+F700–U+F8FF) are ignored.
  - Keys pressed with Cmd or Ctrl are skipped.
  - `TextBuffer` is a port of screenpipe's `text_buffer.rs`: a burst splits when (app, window) changes and flushes after 300 ms idle. Each flush emits a `text` event if typed-text recording is on, and always requests a `typing_pause` trigger.
- **Secure Input:** `IsSecureEventInputEnabled()` is checked on every key-down. While it is on, the key is dropped and the buffer is discarded.
- **Scroll:** `ScrollBuffer` is a port of screenpipe's `scroll.rs` (400 ms gap, 1 s maximum burst, split on target pid, app, or window). Each flush emits `scroll` and requests `scroll_stop`.
- **Focus:**
  - `NSWorkspace.didActivateApplicationNotification` emits `app_switch` and re-attaches an `AXObserver` to the new frontmost pid.
  - The observer subscribes to `kAXFocusedWindowChangedNotification` and `kAXMainWindowChangedNotification` on the app, and to `kAXTitleChangedNotification` on the focused window.
  - A changed title emits `window_focus`.
  - The observer is removed before re-attaching and on shutdown. Screenpipe found that leaked observers replay keystrokes in Chromium apps.
- **Clicks:**
  - On mouse-down, `Recorder` sends (point, target pid, time) to `ClickAttributor` on the ax queue.
  - `ClickAttributor` calls `AXUIElementCopyElementAtPosition`. It drops the click if the element's pid doesn't match the target pid, if it is our own pid, or if the request is more than 2 s old.
  - It walks `AXParent` up to the `AXWindow` to get the window title.
  - Naming follows the spec: title → description → value (buttons, links, menu items) → role description.
  - Attribute reads are batched with `AXUIElementCopyMultipleAttributeValues`.
  - Privacy checks run on the clicked app and window, not the focused one.
- **Browser URL:** the reader finds the first `AXWebArea` within depth 12 of the window and reads `AXURL`. This works for Safari and for Chromium once its accessibility tree is active. For Electron and Chromium apps, `AXManualAccessibility = true` is set once per pid to turn the tree on. `AXEnhancedUserInterface` is never set, because screenpipe documents that it breaks window animations.
- **Event → frame link:**
  - Each `UIEvent` gets an in-memory `token` (UUID). A trigger carries the tokens of the events that caused it.
  - `EventWriter.insertFrame` first flushes pending events, then inserts the frame, then runs `UPDATE ui_events SET frame_id = ? WHERE id IN (…)`.
  - It resolves tokens through a bounded token→rowid map holding the last 1000 events.
  - This is screenpipe's correlation-id scheme with the cross-process parts removed.

### 4. Capture scheduling as a pure state machine

`CaptureScheduler` holds `lastCaptureAt`, `lastTypingCaptureAt`, `lastStoredAt`, `lastContentHash` and an optional deferred trigger. It exposes two functions:
- `decide(trigger, now) -> .capture | .defer(until:) | .drop`. This applies the 200 ms debounce, the 1.5 s `typing_pause` floor, and the hard-checkpoint bypass.
- `shouldStore(hash, trigger, now) -> Bool`. This applies dedup, the hard-checkpoint bypass, and the 30 s forced write.

`CaptureEngine` runs one loop. It pulls triggers from an `AsyncStream`, merges a burst the way screenpipe's `reduce_drained_triggers` does (the last checkpoint wins, and tokens are unioned), and also wakes for deferred triggers and the 30 s idle timer.

The `visual_change` trigger (screen changes with no input) is left out of v1. The idle fallback covers that case less precisely. Alternative considered: port the pixel-diff probe. Rejected for v1 because it means screenshotting every 3 s even when nothing is happening.

### 5. Screenshot via `SCScreenshotManager`, one display, no persistent stream

- **Which display:** the bounds of the focused window (`AXPosition`/`AXSize`) pick the `CGDirectDisplayID`. If there is no window, the display under the cursor is used.
- **The screenshot:**
  - It is taken with `SCScreenshotManager.captureImage(contentFilter:configuration:)`, which needs macOS 14 and sets our minimum version.
  - The content filter is the display, excluding our own app and any running excluded apps, so their windows aren't drawn.
  - The output is sized to at most 1920 px wide.
  - `SCShareableContent` is cached and refreshed when displays or running apps change.
- **Writing the image:** it is encoded as JPEG at quality 0.8 with `CGImageDestination`. `SnapshotStore` writes it to `snapshots/YYYY-MM-DD/<epoch_ms>_m<displayID>.jpg`. `device_name` is `monitor_<displayID>`, screenpipe's format.
- **Alternative considered:** a persistent `SCStream` per display, as screenpipe uses. It has lower latency per capture but brings stream lifecycle, stall watchdogs and frame buffering. For v1 the cost of a one-shot screenshot (tens of ms) is acceptable. The `ScreenCapturer` interface lets us switch later.

### 6. Window text, hash, OCR

- **`WindowTextReader`:**
  - It walks the focused window depth-first, within screenpipe's limits: depth 35, 5000 nodes, 250 ms.
  - It skips the roles screenpipe skips: scroll bars, images, splitters, menus, toolbars, progress and busy indicators, and `AXSecureTextField`.
  - Text is taken from the value of static text, text fields and text areas, and from the title of headings, links, buttons and cells.
  - Lines are joined with `\n`, with consecutive duplicates removed.
  - For each piece of text it records whether it came from a control role (button, menu item, tab, toolbar item). That feeds the thin-text rule.
- **`ContentHash`:** FNV-1a 64-bit over the UTF-8 text, stored as `Int64`. Swift's `Hasher` is seeded per process, so it can't be used for a persistent hash.
- **Thin-text rule:** text is thin if it is under 100 characters, or if under 30% of its characters come from non-control roles. That is screenpipe's `a11y_content_is_thin` without its canvas-app list.
- **OCR:** when text is thin, the screenshot is cropped to the focused window and run through `VNRecognizeTextRequest` (accurate, with language correction) on a utility queue. `text_source` is `ocr` when the AX text was empty and `hybrid` otherwise, with `full_text` set to AX text + `\n` + OCR text.
- **No screenshot:** if Screen Recording is missing, no screenshot is taken and `text_source` is `accessibility` (or null if there is no text).

### 7. Storage with GRDB

- **Connection:** a `DatabasePool` in WAL mode with `busy_timeout` 5 s, so the menu's counts and outside `sqlite3` readers don't block writes.
- **Migrations:** GRDB's `DatabaseMigrator`, with named migrations (`v1_frames`, `v1_ui_events`). The SQL is the exact DDL from the activity-storage spec, copied from screenpipe's final schema minus unused columns. `frames_fts` uses external content (`content='frames'`) and the `frames_ai`/`frames_ad`/`frames_au` triggers from screenpipe migration `20260415000000`.
- **Timestamps:** stored as ISO-8601 UTC text with milliseconds (`2026-12-05T10:00:00.123Z`). Screenpipe stores RFC 3339 text, and this sorts lexically.
- **`EventWriter`:**
  - It is an actor that buffers events and flushes at 100 events or 1 s, in one transaction per flush.
  - A frame insert is its own transaction, preceded by an event flush.
  - On a write failure the batch is kept and retried. The buffer is capped at 1000 events, and the oldest are dropped with a log line beyond that.
  - `shutdown()` flushes synchronously.
- **Snapshot files:** the JPEG is written before the row is inserted. If the insert throws, the file is deleted, which satisfies the orphan-free requirement.

### 8. Recording gate and system state

`Recorder` computes `isRecording = !userPaused && !systemSuspended`.
- `systemSuspended` comes from `com.apple.screenIsLocked` / `screenIsUnlocked` and `com.apple.screensaver.didstart` / `didstop` (distributed notifications), plus `NSWorkspace.willSleep` / `didWake`.
- The gate is checked when input arrives and again in `CaptureEngine` just before the frame is written. A capture that started before a pause but finished after it is discarded, along with its JPEG.
- When the gate closes, text and scroll buffers are discarded and the deferred trigger is cleared.
- When it reopens, a new `session_id` (UUID) starts and an `app_switch` checkpoint is requested.

### 9. Permissions and startup

- **Checks:**
  - Accessibility: `AXIsProcessTrusted()`
  - Input Monitoring: `CGPreflightListenEventAccess()`
  - Screen Recording: `CGPreflightScreenCaptureAccess()`
- **Refresh:** `SystemState` re-checks every 3 s. Each subsystem starts as soon as its permission appears.
  - Creating the tap needs Input Monitoring.
  - Focus tracking only needs NSWorkspace for `app_switch`. It also needs Accessibility for window titles.
- **Menu actions:** these call `CGRequestListenEventAccess()` / `CGRequestScreenCaptureAccess()` the first time, then open `x-apple.systempreferences:com.apple.preference.security?Privacy_<Pane>`.
- **Settings:** stored in `UserDefaults` (`recordTypedText` = true, `userPaused` = false, `excludedApps` = the default list).

### 10. Packaging and signing

- **Build:** `scripts/build-app.sh` runs `swift build -c release`. It assembles `build/Neuroprod Observer.app` with `Contents/MacOS/NeuroprodObserver` and `Contents/Info.plist`:
  - `LSUIElement` = true
  - `CFBundleIdentifier` = `com.neuroprod.observer`
  - `LSMinimumSystemVersion` = 14.0
- **Signing:**
  - It signs with `$SIGN_IDENTITY` if set. Otherwise it uses the first "Developer ID Application" or "Apple Development" identity from `security find-identity`. If there is none, it signs ad-hoc.
  - The app is not sandboxed, because the event tap and AX need that. It is signed with hardened runtime.
- **Why the identity matters:** macOS ties permission grants to the code signature. With a stable identity, grants survive rebuilds. With ad-hoc signing, every build has to be granted again. The script prints which case applies.

### 11. Testing

`swift test` uses Swift Testing and covers `ObserverCore`:
- `TextBuffer`: backspace, splitting on window change, the 300 ms flush with a fake clock.
- `ScrollBuffer`: the gap, the 1 s split, summing.
- `CaptureScheduler`: debounce, the typing floor and its deferral, hard-checkpoint bypass, dedup, the 30 s forced write.
- `PrivacyPolicy`: excluded-app substring matching, private titles in several languages, password-field detection.
- The thin-text rule and FNV hash vectors.
- `AppDatabase`: migrations on a temp file, FTS insert/update/delete triggers, batch flush, the token→`frame_id` link, and snapshot cleanup when an insert fails.

The `ObserverMac` adapters are checked manually against the spec scenarios using `sqlite3` queries listed in tasks.md.

## Risks / Trade-offs

- **[Chromium and Electron apps expose little AX text]** → `AXManualAccessibility` on Electron, and OCR fallback through the thin-text rule.
- **[Screen Recording grant may only take effect after relaunch]** → the menu shows "Relaunch to apply" when the grant is detected but capture still fails.
- **[A one-shot screenshot per capture costs more than a stream]** → it is bounded by the 200 ms debounce and dedup. It can move to a persistent `SCStream` behind the same interface.
- **[An AX call hangs in an unresponsive app]** → messaging timeouts, the 250 ms walk budget, and a single ax queue, so at worst one capture is late. Click requests older than 2 s are dropped.
- **[Typed text is sensitive]** → it is on by default by decision. Excluded apps, private windows, password fields and Secure Input always block it. Pausing clears the buffers, and the toggle sits at the top level of the menu.
- **[The event tap is disabled by the system under load]** → re-enable on `tapDisabledBy*`, and log when it happens.
- **[No `visual_change` trigger]** → a video or auto-updating page between inputs is captured only every 30 s. This is an accepted v1 limitation.
- **[Unbounded disk growth]** → there is no retention in v1. "Open Data Folder" makes the size visible. Retention is a follow-up change.

## Migration Plan

This is a new app with no existing data. Later schema changes ship as new named GRDB migrations. Rolling back means deleting the app. The data folder can be removed by hand.

## Open Questions

- Should frames on secondary displays ever be captured, for example on `click` there? This is deferred; the trigger already carries the click point, so it can be added without changing the schema.
