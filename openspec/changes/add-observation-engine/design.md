# Design

## Context

This sets the project's structure. See proposal.md for motivation and the specs for required behavior.

The reference design is screenpipe's macOS capture engine: `crates/screenpipe-a11y` (input and Accessibility), `crates/screenpipe-engine/src/event_driven_capture.rs` (trigger loop), `crates/screenpipe-capture/src/paired_capture.rs` (screenshot + text pairing), and `crates/screenpipe-db` (schema). Research notes with file references are in `.context/screenpipe-research.md` (workspace-local, not committed). We copy its behavior and names, not its code.

Toolchain on the development machine: Swift 6.2, Xcode 26, macOS 26; no xcodegen or Tuist; a Developer ID signing identity is available in the keychain.

## Goals / Non-Goals

**Goals:**
- A pipeline shaped like screenpipe's, so later work can port its features one at a time: input → semantic events → triggers → paired capture → batched writes.
- Keep the decision logic (aggregation, debounce, dedup, privacy rules, schema) in plain Swift with no system calls, so `swift test` covers it without any macOS permissions.
- Keep every system API behind a small adapter, so adapters can be swapped or improved without touching logic.
- Store rows that mean what screenpipe's rows mean: the same event types, the same column semantics (`text_length`, `app_pid`, `browser_url`, `modifiers` for clipboard, `element_bounds` and `element_ancestors` JSON), and the same byte-based truncation. Where we deliberately differ, the reason is written down in §3.

**Non-Goals:**
- Matching screenpipe's performance work in v1: Warm/Cold monitor states, retained AX trees, power profiles, and the adaptive scroll cadence (`scroll_interval_ms`, 1–5 s) that depends on them. The scroll buffer's 1 s maximum burst is fixed at creation.
- An `elements` table, `accessibility_tree_json`, or `simhash`. These can be added later as new columns or tables.
- A settings window. The excluded-app list is editable with `defaults write` only.

## Decisions

### 1. Package layout: three targets in one Swift package

```
Package.swift                      (swift-tools 6.0, macOS 14+)
Sources/
  ObserverCore/        pure logic + storage; no AppKit/AX/CG/SCK imports
    Model/             UIEvent (+ row columns), Frame, CaptureTrigger, ElementContext, Modifiers, screenpipe text/JSON helpers
    Aggregation/       TextBuffer, ScrollBuffer, key/clipboard classification, MouseMoveThrottle, ClipboardGate
    Recording/         RecorderCore (the Recorder's decisions: routing, gate, sessions, settings)
    Capture/           CaptureLoop (per-pass loop state), CaptureScheduler, TriggerQueue, ContentHash, TextQuality (thin-text rule), FrameContent (text_source/full_text/hash), FrameComparer, VisualChangeProbe, StreamLivenessWatch
    Privacy/           PrivacyPolicy (excluded apps, private windows, password fields), BrowserPrivacy (browser catalog, AppleScript parser, incognito-title cache), PIIRedactor
    Storage/           AppDatabase (GRDB, migrations), EventWriter, SnapshotStore
  ObserverMac/         system adapters
    InputTap           CGEventTap on a dedicated thread
    FocusTracker       NSWorkspace + AXObserver → app/window changes
    ClickAttributor    AX hit-test → ElementContext
    WindowTextReader   bounded AX tree walk of the focused window
    ScreenCapturer     persistent ScreenCaptureKit stream of the focused display
    TextRecognizer     Vision OCR
    ClipboardMonitor   NSPasteboard reads on Cmd+C/X/V and a 750 ms changeCount poll
    BrowserPrivacyProbe  Automation permission check + osascript incognito query for Chrome-based browsers; `FrameGate` combines it with `allowsFrame`
    SystemState        lock/sleep/screensaver, permissions
  NeuroprodObserver/   executable: AppDelegate, MenuBarController, ObserverPipeline (startup/shutdown), Recorder and CaptureEngine actors (timers and I/O)
Tests/ObserverCoreTests/
scripts/build-app.sh   build, assemble .app, sign
Resources/Info.plist
```

Rationale: `ObserverCore` is where bugs would be costly (privacy rules, dedup, schema), and it is the part we can test without permissions. Alternatives: a single target was rejected because the tests would have to link AppKit and SCK and the boundary would blur. A hand-made Xcode project was rejected because there is no generator here, and `.pbxproj` files are hard to review.

### 2. Data flow and threading

```
InputTap thread (CFRunLoop)          main thread                     "ax" serial queue
  CGEvent → RawInput ──┐        FocusTracker (NSWorkspace+AXObserver)    ClickAttributor
                       │        ClipboardMonitor (pasteboard) ──┐       WindowTextReader
                       ▼               │                        │
                 Recorder (actor) ◄────┴────────────────────────┘
                   ├ RecorderCore: recording gate, sessions, settings (privacy enforced by the adapters)
                   ├ TextBuffer / ScrollBuffer (timers: 300 ms / 400 ms / 1 s)
                   ├ UIEvent ──────────────► EventWriter (actor, GRDB DatabasePool)
                   └ CaptureTrigger ──► CaptureEngine (actor)
                                          ├ CaptureLoop (scheduler, visual probe, liveness)
                                          ├ WindowTextReader (ax queue) → text, hash
                                          ├ ScreenCapturer (stream frame or one-off) → CGImage
                                          ├ TextRecognizer if thin
                                          └ EventWriter.insertFrame(...)
```

- **Tap callback:** it copies fields out of the `CGEvent` (type, location, button, click count, flags, target pid, receiver window id, unicode string, keycode, scroll deltas) into a `RawInput`, stamps it with the current `FocusSnapshot` (a lock read, no IPC), and hands it to `Recorder`. As screenpipe's `tap_callback`, it drops keys, moves and scrolls whose focus fails `allowsFocusEvents`, and the Recorder attributes them to `input.focus`, never to a later focus; clicks pass and are checked against the hit-tested app. It never makes AX calls. **Deliberate difference:** the tap sits at `cgAnnotatedSessionEventTap`, not screenpipe's session location, where (verified on macOS 26) a mouse-down's target pid is still the frontmost app and its receiver window is empty, so screenpipe's pid cross-check drops every first click into a background window. It re-enables the tap on `tapDisabledByTimeout` and only logs `tapDisabledByUserInput`, as screenpipe does. Moves and drags are in the mask only when `captureMouseMove` is on.
- **Back-pressure:** the hand-off is a non-blocking `yield` into a bounded `AsyncStream` with `.bufferingOldest`, so the callback never waits and, when the Recorder falls behind, new input is dropped while input already accepted is kept. Screenpipe gets the same guarantees with `try_lock` in the callback plus a bounded pending queue and retry slot inside its text buffer, because there the buffer is shared between the tap thread and the drain loop. Here the buffers belong to the Recorder actor, a burst split is returned synchronously, and write retries live in `EventWriter` (1000-event cap), so the buffers need neither. The same structure gives screenpipe's "PII runs once" guarantee (its retry slot carries a `prepared` flag so a retried event isn't redacted twice): redaction happens once when an event is built or a burst is flushed, and `EventWriter` only ever retries finished rows.
- **Two serial AX queues:** click attribution and the focused-element read share one, the equivalent of screenpipe's `AX_QUERY_LOCK` (concurrent AX queries there can crash); the focused-element read skips when it is busy. Window walks run on a second queue, because screenpipe's walker never takes that lock; a click's 2 s age is checked before it waits. Every element gets a 0.1 s messaging timeout (0.2 s in walks) via `AXUIElementSetMessagingTimeout`, and the system-wide element gets 1 s.
- **`Recorder` actor:** it runs `RecorderCore`, which owns session state, the aggregation buffers and the recording gate; the actor keeps only the timer and I/O. Timers are `Task.sleep`-based tasks that are cancelled and re-armed. Buffers take `now` and the event stamp from the caller and expose a `deadline`, so tests control time. Screenpipe polls its buffers every 10 ms on the tap thread, so a pause is never noticed late; our actor timer can fire late, so `push` also ends a burst whose idle deadline has already passed. The resulting rows are the same.
- **Concurrency mode:** Swift 6 language mode. C callbacks such as the tap and `AXObserver` use a small `@unchecked Sendable` box that holds a weak reference to the owner. If strict checking blocks progress in `ObserverMac`, that target alone may drop to the Swift 5 mode.

### 3. Turning raw input into events (screenpipe's rules)

- **Typing:**
  - Characters come from the event's unicode string (`CGEvent.keyboardGetUnicodeString`), and every character it holds is kept. **Deliberate difference:** screenpipe intends to be layout-aware through `UCKeyTranslate`, but since macOS 26.5 asserts when Text Input Source APIs run off the main thread and its tap runs on a background thread, it always falls back to a hard-coded US keycode table, so AZERTY or QWERTZ users get the wrong letters recorded. For ordinary letters, digits and punctuation on a US layout both approaches record the same text. Because we record what macOS reports, we also differ from screenpipe's US table in these cases: keypad digits and operators are text, Option characters (⌥e → é) are recorded as typed, and Caps Lock + Shift gives the uppercase letter macOS types. We never call `UCKeyTranslate` or TIS APIs.
  - Backspace (keycode 51) pops the last Unicode scalar, as screenpipe pops a Rust `char`. Return becomes `\n` and Tab becomes `\t`.
  - Other control characters and the function-key range (U+F700–U+F8FF) are ignored. Keypad Enter reports U+0003, so it is not text, as in screenpipe.
  - Keys pressed with Cmd or Ctrl are not text.
  - `TextBuffer` is a port of screenpipe's `text_buffer.rs`: a burst splits when the app name or window title changes (screenpipe's comparison; pid and URL are not part of it) and flushes after 300 ms idle. Each flush emits a `text` event if typed-text recording is on, and always requests a `typing_pause` trigger. `discard()` drops a burst on pause or lock; screenpipe has no equivalent, and our privacy spec needs it.
- **Key events (off by default, `captureKeystrokes`):** a key-down that is not added to text — a Cmd/Ctrl chord, or a key that produces no text — becomes a `key` event with `key_code` and `modifiers`, and requests `key_press`. This is screenpipe's key-down flow.
- **Mouse move (off by default, `captureMouseMove`):** mouse-moved and dragged events become `move` events only when the pointer is at least 5 points from the last recorded position (seeded at (0, 0)). No trigger.
- **Clipboard (on by default, `captureClipboard`, `captureClipboardContent`):**
  - Cmd (without Ctrl) + C, X or V asks `ClipboardMonitor` to read the pasteboard, 50 ms later for copy and cut so the pasteboard is updated, immediately for paste.
  - A 750 ms poll of `NSPasteboard.changeCount` emits op `p` for changes made any other way (menus, drag, other apps). It is seeded with the count at start, so content copied before launch is not recorded, and it keeps working without Input Monitoring.
  - A read is taken only when the change count is the same before and after reading (up to three tries), so content is never labeled with the wrong change.
  - `ClipboardGate` (pure, screenpipe's `ClipboardDelivery`), shared by the shortcut path and the poll and seeded with the change count at start, drops a copy, cut, or polled event whose change count is not newer than the last admitted one; paste always passes. As in screenpipe, a change is admitted only after the focus check passes, and requests and poll ticks run on one serial queue, so a read and its admission can't be overtaken.
  - `changeCount` is read off the main thread; only the string read hops there, bounded by 2 s. On a timeout the event is kept without text and content reading stops for the session. Known gap, as in screenpipe: a copy in an excluded app followed by a switch within one poll interval can be recorded by the poll under the next app.
  - Text is truncated to 1000 bytes and then PII-redacted, in screenpipe's order. The op's ASCII code goes to `modifiers` and the text to `text_content`. Each event requests a `clipboard` trigger.
- **Attribution and row semantics (screenpipe's `to_db_insert`):**
  - `app_pid` is stored only for `app_switch`. `browser_url` is stored only for clicks.
  - `app_switch` and `window_focus` carry the focused element's context; `app_switch` rows have no window title.
  - Truncation always runs before PII redaction (clipboard text, element values); typed text is redacted when a burst is flushed. Element names and descriptions are not redacted; ancestor names are.
  - Truncation is by UTF-8 bytes: text longer than N bytes is cut at a character boundary at or below N−3 bytes and gets `...` appended. Limits: element name and description 200, click value 500, focused-element value 1000, window titles 200, clipboard 1000.
  - `text_length` is the UTF-8 byte length of `text_content` for every row that has one.
  - `element_bounds` (`{"x","y","width","height"}`) and `element_ancestors` are written with Foundation's `JSONEncoder` (sorted keys). They equal screenpipe's JSON as values, not byte for byte: keys are alphabetical and whole numbers are written as `10`, not `10.0`. Every JSON reader treats them the same, so we do not hand-write serde's format. **Deliberate difference:** bounds with a non-finite number are not stored; screenpipe writes `{"x":null,…}`, which its own reader cannot parse back.
  - `UIEvent.columns` in ObserverCore is the single place that maps an event to these columns.
- **Scroll:** `ScrollBuffer` is a port of screenpipe's `scroll.rs` (400 ms gap, 1 s maximum burst, split on target pid, app name, or window title). Ticks without movement are ignored. A tick whose target pid is not the focused app's is unattributed (no app name or window title), so a background-window scroll is never mislabeled. Sums are clamped to the 16-bit range at flush, as screenpipe stores them. Each flush emits `scroll` and requests `scroll_stop`.
- **Focus:**
  - The focused app is the system-wide `AXFocusedApplication` (NSWorkspace's frontmost app without Accessibility). NSWorkspace activation, space change, unhide, wake and session activation trigger a refresh; a new app emits `app_switch` and re-attaches the `AXObserver`.
  - The observer subscribes on the app element to app activated/deactivated, focused window changed, focused UI element changed and title changed (screenpipe's set). Focus events carry no URL.
  - A changed title, or an app change, emits `window_focus` (screenpipe's rule) with the app name, the title, and the focused element's context.
  - The observer is removed before re-attaching and on shutdown. Screenpipe found that leaked observers replay keystrokes in Chromium apps.
- **Clicks:**
  - Only left and right mouse-down are recorded, as screenpipe's tap mask does.
  - On mouse-down, `Recorder` sends (point, target pid, time) to `ClickAttributor` on the ax queue.
  - `ClickAttributor` calls `AXUIElementCopyElementAtPosition`. It drops the click if the element's pid doesn't match the target pid, if it is our own pid, or if the request is more than 2 s old.
  - It walks `AXParent` up to the `AXWindow` to get the window title, collecting at most 12 ancestors (15 ms budget) with role and title-or-description. `ElementContext` stores them root-first, trimmed and capped, as screenpipe's `ancestors_to_json` does.
  - Naming follows the spec: title → description → value (buttons, links, menu items) → role description.
  - Attribute reads are batched with `AXUIElementCopyMultipleAttributeValues`.
  - If the hit-test element has no name, it searches up to 5 levels below for the deepest, then smallest, labeled element containing the pointer (at most 96 elements), as screenpipe's `find_labeled_descendant_at` does.
  - A password field (screenpipe's `is_password_field` roles and name list) gets name "[password field]" and keeps only role and bounds: no value, description, or ancestors, because surrounding container names often reveal the site or account. The same applies to the focused element on `app_switch` / `window_focus`.
  - Privacy checks run on the clicked app and window, not the focused one.
- **Browser URL:** for known browsers, `AXDocument` (http/https), else the first `AXWebArea`'s `AXURL` within depth 12 (75 visits), else a URL-like text field within depth 5, as screenpipe; read by the walker for frames and by `ClickAttributor` for clicks. To turn on Chromium and Electron trees, the walker sets `AXManualAccessibility` once per pid (again after 5 min unseen), plus `AXEnhancedUserInterface` only when the focused element is not editable, screenpipe's gating against the text-input and animation bugs it causes. Excluded apps are never touched, and `AXManualAccessibility` is cleared on shutdown.
- **Event → frame link:**
  - Each `UIEvent` gets an in-memory `token` (UUID). A trigger carries the tokens of the events that caused it.
  - `EventWriter.insertFrame` first flushes pending events, then inserts the frame, then runs screenpipe's guarded `UpdateUiEventFrameId` per event: only a null `frame_id`, and only when the frame has the event's app, window title and (if set) URL.
  - It resolves tokens through a bounded token→rowid map holding the last 1000 events.
  - This is screenpipe's correlation-id scheme with the cross-process parts removed; the token is a UUID instead of a counter.

### 4. Capture scheduling as a pure state machine

`CaptureScheduler` holds `lastCaptureAt`, `lastStoredAt`, `lastContentHash` and an optional deferred trigger. It exposes two functions:
- `decide(trigger, now) -> .capture | .deferred(until:) | .debounced`. This applies the 200 ms debounce, the 1.5 s floor for the soft checkpoints (`typing_pause`, `key_press`, `clipboard`) counted from the last capture of any kind, and the checkpoint bypass.
- `shouldStore(hash, trigger, now) -> Bool`. This applies dedup, the hard-checkpoint bypass, and the 30 s forced write.

`CaptureEngine` runs screenpipe's loop. The Recorder pushes triggers into a `TriggerQueue` (4096, oldest dropped) held by the engine's `CaptureLoop`. Each pass sleeps `pollInterval` (250 ms) when the queue is empty, then drains it, merging the way screenpipe's `reduce_drained_triggers` does (the last checkpoint wins, and tokens are unioned). A pass that drains nothing asks `pollActivity` (idle, then the held soft checkpoint) and then `VisualChangeProbe`, which compares the stream's latest frame (a one-off screenshot only when the stream has none) and requests `visual_change`. Screenpipe moved from awaiting its channel to this sleep-then-drain because the waiting task sometimes never resumed in production.

### 5. Screenshot from a persistent `SCStream` of one display

- **Which display:** the center of the focused window (`AXPosition`/`AXSize`) picks the `CGDirectDisplayID`, with half-open bounds. If there is no window, the display under the cursor is used.
- **The screenshot:**
  - It comes from one `SCStream` of that display at 2 fps (screenpipe's macOS 14+ screenshot source), which keeps the latest complete frame and counts every callback for `StreamLivenessWatch`. Focus, click and visual-change captures, and any capture after the focused app changed, take a one-off `SCScreenshotManager` screenshot with the same filter so the pixels are current; the rest read the latest frame, falling back to a one-off screenshot when the stream fails. This is screenpipe's `sck-rs` model, which matches our exclusion filter. macOS 14 sets our minimum version.
  - The content filter is the display, excluding our own app, any running excluded apps, and every app showing a private window (by its window-list title, or the browser's answer with Automation) with that app's other titled windows excepted back in, since ScreenCaptureKit can't exclude single windows next to whole apps. The exclusion is worked out per capture within 5 s, with screenpipe's `capture_exclusions.rs` fallback tiers. The stream is recreated when the exclusion or the display changes, released on pause, lock and when focus leaves the display, and rebuilt after unlock, wake or display reconfiguration (see the frame-capture spec).
  - Capture is at the display's native pixel size (points × pixel scale), with the menu bar on 14.2+, so OCR reads full-resolution text; only the stored JPEG is scaled to at most 1920 px wide.
  - `SCShareableContent` is cached, refreshed when displays or running apps change, and retried (200 ms to 3 s) when it reports no displays while CoreGraphics reports some.
- **Writing the image:** it is encoded as JPEG at quality 0.8 with `CGImageDestination`. `SnapshotStore` writes it to `snapshots/YYYY-MM-DD/<epoch_ms>_m<displayID>.jpg`, with the UTC date as screenpipe's `snapshot_writer`. `device_name` is `monitor_<displayID>`, screenpipe's format.
- **Alternative considered:** screenpipe's whole-display capture with GPU masking of excluded windows against a validated window scene. Rejected: it serves window-title patterns and URL allowlists, which we don't have; our exclusion is done by the content filter, as screenpipe's `sck-rs` stream does.

### 6. Window text, hash, OCR

- **`WindowTextReader`:**
  - It walks the focused window depth-first, within screenpipe's limits: depth 35 (40 for VS Code-like apps, matched by display or executable name, since Cursor now displays as "Grok Build"), 5000 nodes, 250 ms, with the depth restarting inside an `AXWebArea`.
  - It skips the roles screenpipe skips: scroll bars, images, splitters, menus, toolbars, progress and busy indicators, and `AXSecureTextField`.
  - Text is taken from the value of static text, text fields and text areas, and from the title of headings, links, buttons and cells.
  - Lines are joined with `\n` and capped at 50,000 bytes; duplicates are kept, as in screenpipe. With the VS Code terminal focused, the title becomes "Terminal - <session>" and only its rows are kept; otherwise its rows are skipped.
  - For each piece of text it records the role it came from. That feeds the thin-text rule.
- **`ContentHash`:** FNV-1a 64-bit over the UTF-8 text, stored as `Int64`. Swift's `Hasher` is seeded per process, so it can't be used for a persistent hash.
- **Thin-text rule:** screenpipe's `a11y_content_is_thin`. Text is thin if the window title or URL matches its canvas-app lists, if it is under 100 UTF-8 bytes, or if under 30% of its bytes come from roles outside its chrome-role list.
- **OCR:** when the AX text is empty or thin, the screenshot is cropped to the focused window and run through `VNRecognizeTextRequest` (accurate, language correction off as in screenpipe, runs of 30+ digits stripped) on a utility queue. `text_source` is `ocr` when the AX text was empty and `hybrid` otherwise, with `full_text` set to AX text + `\n` + OCR text.
- **No screenshot:** if Screen Recording is missing, no screenshot is taken and `text_source` is `accessibility` (or null if there is no text).

### 7. Storage with GRDB

- **Connection:** a `DatabasePool` in WAL mode with `busy_timeout` 5 s on every connection, so the menu's counts and outside `sqlite3` readers don't block writes.
- **Migrations:** GRDB's `DatabaseMigrator`, with named migrations (`v1_frames`, `v1_ui_events`). The SQL is the exact DDL from the activity-storage spec, copied from screenpipe's final schema minus unused columns. `frames_fts` uses external content (`content='frames'`) and the `frames_ai`/`frames_ad`/`frames_au` triggers from screenpipe migration `20260415000000`.
- **Timestamps:** stored as ISO-8601 UTC text with milliseconds (`2026-12-05T10:00:00.123Z`). Screenpipe stores `to_rfc3339()` text (`+00:00`, variable fraction); fixed-width text with `Z` sorts lexically.
- **`EventWriter`:**
  - It is an actor that buffers events and flushes at 100 events or 1 s, at most 100 events per transaction.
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
  - Input Monitoring: whether the tap could be created, else `CGPreflightListenEventAccess()`
  - Screen Recording: `CGPreflightScreenCaptureAccess()`
- **Refresh:** `SystemState` re-checks every 3 s. Each subsystem starts as soon as its permission appears. As screenpipe's `permission_monitor`, no change is reported for 10 s after unlock, wake or a display change (preflight answers are stale then), and a loss within 5 s of the same permission's previous loss is not reported again.
  - UI event recording (focus tracking, clipboard poll, tap) needs Accessibility, as screenpipe's `start_internal`; without it nothing is recorded.
  - Creating the tap needs Input Monitoring or Accessibility; recording needs Accessibility anyway, so Input Monitoring never limits it.
- **Menu actions:** these call `CGRequestListenEventAccess()` / `CGRequestScreenCaptureAccess()` the first time, then open `x-apple.systempreferences:com.apple.preference.security?Privacy_<Pane>`.
- **Settings:** stored in `UserDefaults` (`recordTypedText` = true, `userPaused` = false, `excludedApps` = the default list, and screenpipe's defaults `captureKeystrokes` = false, `captureMouseMove` = false, `captureClipboard` = true, `captureClipboardContent` = true).

### 10. Packaging and signing

- **Build:** `scripts/build-app.sh` runs `swift build -c release`. It assembles `build/Neuroprod Observer.app` with `Contents/MacOS/NeuroprodObserver` and `Contents/Info.plist`:
  - `LSUIElement` = true
  - `CFBundleIdentifier` = `com.neuroprod.observer`
  - `LSMinimumSystemVersion` = 14.0
- **Signing:**
  - It signs with `$SIGN_IDENTITY` if set. Otherwise it uses the first "Developer ID Application" or "Apple Development" identity from `security find-identity`. If there is none, it signs ad-hoc.
  - The app is not sandboxed, because the event tap and AX need that. It is signed with hardened runtime and the `com.apple.security.automation.apple-events` entitlement, and `Info.plist` carries `NSAppleEventsUsageDescription` for the browser private-window check.
- **Why the identity matters:** macOS ties permission grants to the code signature. With a stable identity, grants survive rebuilds. With ad-hoc signing, every build has to be granted again. The script prints which case applies.

### 11. Testing

`swift test` uses Swift Testing and covers `ObserverCore`:
- `TextBuffer`: backspace, splitting on window change, the 300 ms flush with a fake clock, a late timer.
- `ScrollBuffer`: the gap, the 1 s split, summing, the 16-bit clamp, background-window attribution.
- Row semantics against screenpipe: byte truncation (`truncate` vectors), `text_length`, `app_pid`, bounds and ancestors JSON, clipboard op in `modifiers`.
- Key/clipboard classification, `MouseMoveThrottle`, `ClipboardGate`.
- `PIIRedactor`: screenpipe's pattern cases.
- `CaptureScheduler`: debounce, the soft-checkpoint floor and its deferral, hard-checkpoint bypass, dedup, the 30 s forced write, and the order of a pass that drains nothing; `TriggerQueue` draining and overflow.
- `FrameComparer`, `VisualChangeProbe` and `StreamLivenessWatch`: ports of screenpipe's comparer, visual-check gate and liveness tests, and `image_compare`'s Hellinger vectors.
- `PrivacyPolicy`: excluded-app substring matching, private titles in several languages, password-field detection; `BrowserIncognitoCache` and the AppleScript output parser.
- The thin-text rule and FNV hash vectors.
- `AppDatabase`: migrations on a temp file, FTS insert/update/delete triggers, batch flush, the token→`frame_id` link, and snapshot cleanup when an insert fails.

The `ObserverMac` adapters are checked manually against the spec scenarios using `sqlite3` queries listed in tasks.md.

## Risks / Trade-offs

- **[Chromium and Electron apps expose little AX text]** → `AXManualAccessibility` (and gated `AXEnhancedUserInterface`), and OCR fallback through the thin-text rule.
- **[Screen Recording grant may only take effect after relaunch]** → the menu shows "Relaunch to apply" when the grant is detected but capture still fails.
- **[An always-on stream keeps `replayd` busy and shows the screen-recording indicator]** → 2 fps as screenpipe, released on pause, lock, and when focus leaves the display.
- **[An AX call hangs in an unresponsive app]** → messaging timeouts, the 250 ms walk budget, and serial AX queues, so at worst one capture is late. Click requests older than 2 s are dropped.
- **[Typed text and clipboard content are sensitive]** → both are on by default, as in screenpipe. Excluded apps block all events, and macOS Secure Input keeps keystrokes from the event tap; private windows block clicks and frames but not input (screenpipe parity, see the `capture-privacy` spec). Both pass through `PIIRedactor` before storage. Pausing clears the buffers, and the typed-text toggle sits at the top level of the menu. Known gaps shared with screenpipe: typing in Spotlight is attributed to the previous app; a Chrome-family window with a briefly empty title isn't recognized as private; a copy in an excluded app followed by a switch within one clipboard poll can be recorded under the next app.
- **[The event tap is disabled by the system under load]** → re-enable on `tapDisabledByTimeout`, and log when it happens.
- **[Unbounded disk growth]** → there is no retention in v1. "Open Data Folder" makes the size visible. Retention is a follow-up change.

## Migration Plan

This is a new app with no existing data. Later schema changes ship as new named GRDB migrations. Rolling back means deleting the app. The data folder can be removed by hand.

## Open Questions

- Should frames on secondary displays ever be captured, for example on `click` there? This is deferred; the trigger already carries the click point, so it can be added without changing the schema.
