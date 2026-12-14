# Design

## Context

See proposal.md for why, and the `recording-control` and `activity-views` specs for the required behavior.

Current state that shapes the approach:

- **Targets.** `ObserverCore` (pure logic and storage, GRDB), `ObserverMac` (system adapters) and the `NeuroprodObserver` executable. The executable holds both the menu bar app and the pipeline actors (`ObserverPipeline`, `Recorder`, `CaptureEngine`, `RecordingSignals`, `ObserverSettings`). About 625 declarations in `ObserverCore` and `ObserverMac` are `public`. The only test target, `ObserverCoreTests`, links `ObserverCore` alone.
- **Settings.** `ObserverSettings` reads seven `UserDefaults.standard` keys at launch but saves only `userPaused` and `recordTypedText`. Three options are fixed when their adapter is built:
  - `InputTap` puts mouse moves in its event mask only if `captureMouseMove` was on at creation.
  - `ObserverPipeline` creates the `ClipboardMonitor` only if `captureClipboard` is on.
  - It passes `captureClipboardContent` to the monitor as `readContent`.
  - `RecorderCore` checks all three again.
- **Typing signal.** `lastKeyDownAt` is set in `RecorderCore` on each key-down and published through `Recorder` and `RecordingSignals`. `CaptureEngine.pass` reads it and passes it to `CaptureLoop.next`, which hands it to `VisualChangeProbe.isDue`. It has one use: no visual check runs within 6 s of a key-down.
- **Permissions.**
  - `SystemState` re-checks the three system permissions every 3 s and yields `.permissionsChanged`. `screenRecordingNeedsRelaunch` is computed when read.
  - The browser check (`BrowserPrivacyProbe.runningBrowsers`, `BrowserCheckState`) is polled only while the menu is open.
  - `SystemState.request` doesn't check whether the permission is already granted.
- **Self-exclusion.** It uses `PrivacyPolicy.ownPID`, the current process's pid, so it already follows whatever process hosts the code. Clicks and screenshot windows check it. `allowsFrame` doesn't, so a frontmost host app would have its window text stored in frames. The menu bar app was never frontmost, so this never mattered before.
- **Storage.**
  - Migrations: `v1_frames` and `v1_ui_events`.
  - `frames_fts` is external-content FTS5 over `frames(full_text, app_name, window_name, browser_url)`. Its triggers index only non-empty `full_text`.
  - Timestamps are already UTC ISO-8601 with milliseconds.
  - `snapshot_path` is already absolute.
  - Encodings the views must translate:
    - clipboard operations are ASCII codes in `modifiers`;
    - `button` is 0 or 1;
    - `app_switch` and `window_focus` rows reuse `text_content` for the app name or title.
- **Capture loop.** `CaptureLoop` is a value type of decisions. Its doc comment lists the order in which `CaptureEngine.capture` must call `screenshotPlan`, `shouldStore`, `screenshotTaken` and `finish`. Nothing enforces that order, and no test covers the capture sequence.

## Goals / Non-Goals

**Goals:**
- The compiler enforces the door. Everything a host app can name lives in `ObserverKit`. `ObserverCore` and `ObserverMac` declare nothing `public`.
- Each recording option is decided in one place, `RecorderCore`. Adapters are told what to deliver and never read a setting themselves.
- The data contract is plain SQL that any language can read with nothing but SQLite.
- Fix #1 lands as its own last step, so a regression can be traced to either the move or the refactor.

**Non-Goals:**
- New recording. This change repackages the recorder and records the same data. For example, `browser_url` is set on click events only, as today. Readers get the URL of other events from the linked frame. Filling more rows later doesn't break readers.
- View columns for internal bookkeeping (`relative_ms`, `text_length`, `app_pid`, `content_hash`, `device_name`, `focused`, `accessibility_text`). The views promise only what is stable, and any of these can be added later.
- Changing the excluded-app list at runtime. It is still read when the observer is created.
- Any query helper, MCP server, notification of new rows, or retention policy.
- An app bundle, signing or release pipeline. That belongs to the host app.

## Decisions

### 1. Targets and access levels

```
Package.swift            package "ObserverKit"; products: library ObserverKit, executable observer-probe
Sources/
  ObserverCore/          unchanged role; every `public` becomes `package`; + ObserverSettings (pure)
  ObserverMac/           unchanged role; every `public` becomes `package`
  ObserverKit/           the door (Observer, ObserverStatus, Permission, PermissionState, RecordingOptions)
                         + the actors moved from the executable: Recorder, CaptureEngine, RecordingSignals
  ObserverProbe/         `observer-probe` executable (today's AdapterProbe)
Tests/
  ObserverCoreTests/     as today (`@testable import ObserverCore`), minus MenuStatusTests and todayCounts
  ObserverKitTests/      `import ObserverKit` (not @testable) + the system `SQLite3` module
```

- **`package` access, not `internal`, for the inner modules.** `ObserverKit` and the probe are in the same package, so they still reach the inner modules' declarations. Code outside the package reaches none of them.
- **The public door types are declared in `ObserverKit`, not in `ObserverCore`.** A public type in an inner module would leak, because clients can import a product's transitive modules. ObserverKit maps its door types to the inner ones (`Permission` to `ObserverCore.Permission` plus the browser case, and `RecordingOptions` to `RecorderSettings`).
  - Alternative: `@_exported import ObserverCore` with a few public types. Rejected, because the door would then be spread across modules, and an underscored attribute would be part of the contract.
- **The package is renamed `ObserverKit`.** The data folder name (`NeuroprodObserver`) and the logger subsystem (`com.neuroprod.observer`) stay the same.
- **The probe keeps the developer workflow.** It is the only runnable target left (`swift run observer-probe focus`). Nothing depends on it.

### 2. The door

```swift
@MainActor public final class Observer {
    public nonisolated static var dataDirectory: URL { get }
    public init(dataDirectory: URL = Observer.dataDirectory, defaults: UserDefaults = .standard) throws
    public func start()
    public func shutdown() async
    public private(set) var status: ObserverStatus { get }
    public var onStatusChange: ((ObserverStatus) -> Void)?
    public func setPaused(_ paused: Bool) async
    public func setRecordingOptions(_ options: RecordingOptions) async
    public func requestPermission(_ permission: Permission)
}

public struct RecordingOptions: Sendable, Equatable {   // defaults match the spec
    public var typedText = true, keystrokes = false, mouseMoves = false
    public var clipboard = true, clipboardContent = true
}
public enum Permission: Sendable, CaseIterable { case accessibility, inputMonitoring, screenRecording, browserCheck }
public enum PermissionState: Sendable { case granted, notGranted, needsRelaunch, unavailable }
public struct ObserverStatus: Sendable, Equatable {
    public var isPaused: Bool
    public var options: RecordingOptions
    public subscript(_ permission: Permission) -> PermissionState { get }
}
```

- **One `PermissionState` for all four permissions.** `needsRelaunch` is used only by Screen Recording, and `unavailable` only by the browser check. One enum lets an onboarding screen show every row the same way. Alternatives were four Bools plus a separate browser enum, as today. Rejected, because each new state would then need a new field.
- **The init parameters are for isolation.** Interface tests never touch real data or settings, and see only the public door. They and a host's development builds can point `dataDirectory` and `defaults` at throwaway locations. A normal host still writes `Observer()`. The door keeps its 8 items.
- **`start()` is guarded.** A second call returns at once. Today `systemState.start()` and the event consumer are not guarded.
- **`requestPermission` returns at once.**
  - System permissions show the macOS prompt or open the settings pane as today, and now do nothing when already granted.
  - The browser check runs `BrowserPrivacyProbe.requestPermission` off the main thread for each running browser that hasn't granted Automation. When it finishes, the status is refreshed and announced.
- **`onStatusChange` runs on the main actor and gets the new status.** It is called only when the status actually changed: the observer compares it with the last status it announced.

### 3. Status: one refresh, every 3 s

- `SystemState`'s 3 s re-check also refreshes the browser-check state and `screenRecordingNeedsRelaunch`: it calls the observer back after each check. The status is a pure `ObserverState` in `ObserverCore`, and `StatusAnnouncer` announces it only if it differs from the last one.
  - A sequence number keeps a slow browser query from overwriting a newer answer.
  - The browser query runs off the main thread.
  - It doesn't ask for permission, and it caches grants through `AutomationPermissionCache`.
- Pause and option changes build and announce the status at once.
- Why: the spec asks for changes to be announced within 3 s without a restart. Today the browser state and the relaunch flag change without any event. A single refresh point means every field is fresh whenever the host hears about a change.

### 4. Recording options at runtime (fix #2)

`RecorderCore` maps the options to what the adapters must deliver:

```swift
package struct InputDemand: Sendable, Equatable {
    var mouseMoves: Bool                                // InputTap delivers move/drag events
    var clipboard: ClipboardDemand                      // .off | .eventsOnly | .withContent
}
```

- `Recorder.setOptions` replaces `core.settings`. It then publishes `core.inputDemand` to a lock-backed `InputDemandSignal` (in `ObserverCore`) that `InputTap` and `ClipboardMonitor` read on each event.
- Neither `ObserverPipeline` (now `Observer`) nor any adapter reads an option. `ObserverSettings` loads and saves all five options plus pause in the given defaults, and registers nothing in the host's domain.
- **The tap always taps moves and drops them in its callback when `mouseMoves` is off.**
  - The callback is cheap, and nothing is yielded into the input stream when moves are off.
  - Moves off is the default, so a flood of moves can't push keys out of the stream's 1024-event buffer.
  - Rejected: recreating the tap when the option flips, because input arriving during the restart would be lost. Also rejected: always yielding moves and letting the core drop them, because moves could fill the buffer.
- **The clipboard monitor always exists and starts with the other inputs.**
  - With `.off` it only advances its watermark on the poll, so turning clipboard on later doesn't report a change made while it was off.
  - Turning clipboard back on reseeds the poll watermark and `ClipboardGate` to the current change count at the first tick after the switch, as a recorder restart would. `InputDemandSignal` counts off-to-on switches, so even an off period shorter than a tick is seen.
  - With `.eventsOnly` it never reads the pasteboard string. The current privacy property is kept: content that isn't recorded is never read.
  - `RecorderCore` still emits Cmd+C/X/V read requests only when clipboard is on.
- Why: one decision point for each option is what fix #2 asks for, and runtime toggling for the "what to record" screen needs the same mechanism.

### 5. One "the user is typing" signal (fix #3)

- `TypingSignal` is a lock-backed `Sendable` class in `ObserverCore`.
  - `InputTap` calls `keyDown(at:)` from its callback.
  - The rule `isTyping(now:)` ("a key-down within `VisualChangeProbe.keyboardQuietWindow`") lives in it and is tested.
- `Observer` creates the signal once and gives it to the tap and to `CaptureLoop`'s initializer.
- `RecorderCore.lastKeyDownAt`, the `RecordingSignals` field and the `lastKeyDownAt:` parameter of `CaptureLoop.next` are removed. `RecordingSignals` carries only `isRecording`.
- The tap now records key-downs while paused too. That is harmless, because the loop does no passes while recording is off.

### 6. The host app excludes itself from frames

`PrivacyPolicy.allowsFrame` also rejects `ownPID`.

- While the host app is focused, no frame is stored.
- Its windows were already cut out of screenshots, and clicks on it were already dropped.
- Its `app_switch`, `window_focus`, typing, scroll and clipboard events are still recorded, so analysis can see time spent in the host app.
- This is the only behavior change needed for `capture-privacy` "Observer excludes itself".

### 7. Views: one migration, plain SQL

Migration `v2_activity_views` creates the three views. The full definitions live in one place, `AppDatabase.createActivityViews(_:)`, which runs one private SQL string that drops and recreates all three views. Any later migration that touches `frames` or `ui_events` calls it.

```sql
CREATE VIEW activity_events AS SELECT
  id, timestamp AS occurred_at, event_type AS kind, app_name, window_title, browser_url,
  CASE WHEN event_type IN ('text','clipboard') THEN text_content END AS text,
  CASE WHEN event_type = 'clipboard' THEN CASE modifiers
    WHEN 99 THEN 'copy' WHEN 120 THEN 'cut' WHEN 118 THEN 'paste' WHEN 112 THEN 'changed' END END AS clipboard_action,
  CASE WHEN event_type = 'click' THEN CASE button WHEN 0 THEN 'left' WHEN 1 THEN 'right' END END AS mouse_button,
  click_count, x, y, delta_x AS scroll_dx, delta_y AS scroll_dy, key_code,
  CASE WHEN event_type IN ('click','key') THEN modifiers END AS modifiers,
  element_role, element_name, element_value, element_description, element_bounds, element_ancestors,
  frame_id, session_id AS recording_session_id
FROM ui_events;

CREATE VIEW activity_frames AS SELECT
  id, timestamp AS captured_at, app_name, window_name AS window_title, browser_url,
  NULLIF(full_text, '') AS screen_text, text_source, snapshot_path AS screenshot_path,
  capture_trigger AS "trigger"
FROM frames;

CREATE VIEW activity_frame_search AS
  SELECT rowid AS frame_id, full_text AS screen_text, rank FROM frames_fts
  WHERE full_text != '';
```

- **Translate in the view, store as today.**
  - The CASE expressions turn internal encodings into the spec's values.
  - The masks on `text` and `modifiers` remove the two places where one raw column means different things for different kinds.
  - Rows stay as they are, so no data migration runs, and the raw schema keeps its current meaning for the existing tests.
- **The search view is a single-table select over `frames_fts`.**
  - SQLite flattens it into the outer query, so `s.screen_text MATCH :q` becomes a column filter on `full_text` and uses the FTS index.
  - Checked with sqlite3 3.51: the query plan shows `SCAN frames_fts VIRTUAL TABLE INDEX 32:M0`, `rank` orders correctly, and the query works on a `-readonly` connection.
  - `frames_fts` uses external content, so a scan without MATCH reads every `frames` row, text or not. `WHERE full_text != ''` keeps frames without text out. The view still flattens, MATCH still uses the index, and `rank` is unchanged.
  - A view that joined `frames` would not be flattened, and MATCH on it fails. So readers join `activity_frames` themselves, as in the spec's scenario.
  - Through the view, search covers screen text only. App name, title and URL are filtered with ordinary `WHERE` clauses on `activity_frames`.
  - `bm25()`, `highlight()` and `snippet()` need the FTS table itself and aren't part of the contract.
- **No `frames` session column.** Frames are tied to sessions through their events. The spec doesn't ask for one, and adding a column later is allowed.

### 8. Interface tests

`ObserverKitTests` sees only the door and reads `db.sqlite` through the system `SQLite3` C API on a read-only connection, as an outside reader would. Each test uses a temporary `dataDirectory` and a fresh `UserDefaults(suiteName:)`, and none of them calls `start()`. In a test process with Accessibility, `start()` would record the developer.

The tests cover these spec scenarios:
- Creating an observer:
  - creating with no permissions succeeds;
  - creating with an unwritable directory throws.
- Pause and options:
  - pause persists across a new observer;
  - options persist across a new observer and the defaults are right;
  - a change calls `onStatusChange` once.
- Shutdown: calling it twice does nothing the second time.
- Views:
  - each view's `PRAGMA table_info` has exactly the spec's columns in order;
  - the search query works on a read-only connection.

Which values each column holds is tested in `ObserverCoreTests`: rows are written through `EventWriter` and read back through the views (kinds, masks, clipboard and button names, frame link, search ranking). These tests need `package` internals to write rows. Recording behavior that needs macOS permissions is still checked by hand with `observer-probe`.

### 9. Capture sequence in the loop (fix #1, last)

The sequence moves from `CaptureEngine.capture` into `ObserverCore`. The I/O goes through one protocol. The decisions stay in a pure struct.

```swift
package protocol CaptureShot: Sendable {
    var capturedAt: Date { get }
    func withBGRA<R>(_ body: (BGRAFrame) throws -> R) rethrows -> R?
    func jpeg() async -> Data?                       // encoded before the gate re-check, as today
}
package protocol CaptureIO: Sendable {
    associatedtype Shot: CaptureShot
    var canReadWindows: Bool { get }                 // Accessibility
    var canScreenshot: Bool { get }                  // Screen Recording
    var isRecording: Bool { get }
    var deliverySequence: UInt64? { get }            // for StreamLivenessWatch
    func focus() -> FocusSnapshot                    // the app under its localized name
    func readWindow(pid: Int32, appName: String) async -> WindowTextResult   // FrameGate applied inside
    func allowsFrame(_ target: PrivacyTarget) async -> Bool
    func display(for windowFrame: ScreenRect?) -> UInt32?                   // kept for frames without pixels
    func screenshot(display: UInt32, fresh: Bool) async throws -> Shot?     // nil: exclusions unknown
    func probeFrame() async throws -> Shot?
    func recognize(_ shot: Shot, window: ScreenRect?) async -> String?
    func insertFrame(_ record: FrameRecord, jpeg: Data?, tokens: [UUID]) async throws -> Int64
    func link(tokens: [UUID], toFrame frameID: Int64)                       // returns at once
    func rebuildStream() async
    func releaseStream() async
}
```

- **`CaptureLoop` becomes an actor in `ObserverCore`**, `CaptureLoop<IO: CaptureIO, C: Clock>`. Today's struct, renamed `CaptureDecisions`, keeps the queue, scheduler, probe and liveness state and their tests; the actor is its only caller.
  - It runs the poll loop, the visual check and the full capture sequence, so the order is in one place and can't be gotten wrong.
  - Abandonment (`captureID`, the 20 s `withDeadline`) and the backoff sleep move with it. `withDeadline` moves to `ObserverCore` and takes the clock.
  - Sleeps and `now` come from the injected clock, whose instants are `ContinuousClock`'s, so tests drive settles, timeouts and backoff with a manual clock.
- **An actor, not a value type with an async mutating method.** `push` and `discardPending` arrive while a capture is suspended at an await. With a struct held by the engine, that is an overlapping-access violation. An actor's separate stored properties don't have that problem.
- **`CaptureEngine` becomes `MacCaptureIO`** in `ObserverKit`. It is the adapter behind `CaptureIO`:
  - `WindowTextReader`, `ScreenCapturer` and `display(for:)`, `TextRecognizer` and `FrameGate`;
  - `EventWriter` and `SystemState.reportScreenEnumeration`; it logs screenshot errors.
  - `CapturedFrame` conforms to `CaptureShot`. `WindowText` and `WindowTextResult` move to `ObserverCore`, because they hold only Core types.
- **Tests.** A fake `CaptureIO` records calls and returns scripted results, and a manual clock drives the sleeps. The tests cover the sequence: dedup before the screenshot, the settle on an app change, fail-closed on unknown exclusions, the gate re-check before insert, linking for deduped and discarded captures, a timed-out capture never writing, and the backoff.
- Rejected: keeping the engine and documenting the order better. The order would still be enforced only by review, and it would stay untested.

## Risks / Trade-offs

- [A host-app permission prompt names the host, not "Neuroprod Observer"] → The README lists what the host must include: usage descriptions, the Apple Events entitlement, a stable bundle ID and signing team, and a call to `shutdown()` on quit.
- [Settings written under `com.neuroprod.observer` are lost] → Accepted; the proposal calls it out. The menu app had few users, all of them developers.
- [The tap's callback runs on every mouse move even when moves are off] → The work is one lock read and a return, with no allocation and no yield. It is on the tap thread, not the main thread.
- [The browser query every 3 s while a browser runs] → It is a cached Automation lookup, and the 30 s recheck rule for denials still applies. It never prompts.
- [A migration that forgets to recreate the views] → An `ObserverCoreTests` check compares each view's `PRAGMA table_info` after all migrations with a list frozen in the test. The interface tests check the same lists from outside.
- [`trigger` and `text` are SQL keywords] → In SQLite they work unquoted as column names (checked). The README quotes `"trigger"` in its examples for other SQL tools.
- [Fix #1 changes timing in the hot path] → It lands last, after the move is tested. The probe is checked by hand with each trigger kind before and after.
- [`InputTap` writes key-downs into `TypingSignal` while paused] → No visual check runs while paused, and after a resume the 6 s quiet window is the right behavior anyway.

## Migration Plan

1. **Move.** Create the `ObserverKit` and `ObserverProbe` targets, move the pipeline actors, delete the app files and switch the inner modules to `package`. `swift build` and `swift test` stay green throughout.
2. **Door.** Add the door types, the init parameters, the start guard, the single status refresh, `setRecordingOptions` and fixes #2 and #3, then the own-pid frame rule.
3. **Views.** Add `v2_activity_views` and its tests, then the interface tests, then the README.
4. **Fix #1.** Make `CaptureLoop` an actor over `CaptureIO`, with its fake-backed tests, then check by hand with the probe.

Each step is its own commit. Rollback means reverting the step. The only lasting change on a user's disk is `v2_activity_views`, which only adds views and leaves the tables untouched.
