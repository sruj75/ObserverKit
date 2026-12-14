# Tasks

## 1. Library package

- [x] 1.1 Rename the package to `ObserverKit` with a library product `ObserverKit` and an executable product `observer-probe`. Move `Sources/NeuroprodObserver/Pipeline/*` into an `ObserverKit` target and `AdapterProbe` into an `ObserverProbe` target. Verify that `swift build` and `swift test` pass.
- [x] 1.2 Delete the menu bar app:
  - `AppDelegate`, `MenuBarController` and `main.swift`;
  - `scripts/build-app.sh`, `Resources/Info.plist` and `Resources/NeuroprodObserver.entitlements`;
  - `RecordingIndicator` and `PermissionRowState`;
  - `AppDatabase.todayCounts` and `ActivityCounts`, with their tests. Keep the `BrowserCheckState` tests.
  - `Permission.displayName`, and the `build/` entry in `.gitignore`.

  Verify that `swift build` and `swift test` pass and that `grep -rn "MenuBarController\|todayCounts\|build-app" Sources Tests` finds nothing.
- [x] 1.3 Change every `public` declaration in `ObserverCore` and `ObserverMac` to `package`. Verify that `grep -rn "public " Sources/ObserverCore Sources/ObserverMac` finds nothing and that `swift build` and `swift test` pass.
- [x] 1.4 Add an `observer` mode to `observer-probe` that runs the full observer headless until Ctrl+C. It takes stdin commands to pause, resume, set each recording option and request each permission, and prints the status line whenever it changes, re-checking it every 3 s. Only pause and typed text apply at once; the other options are saved and apply on the next start until 2.2 and 2.3. Ctrl+C, SIGTERM and SIGHUP shut it down cleanly. Verify by hand: `swift run observer-probe observer` writes `app_switch`, `window_focus`, `click` and `text` rows and frames to `db.sqlite`.

## 2. Control door

- [x] 2.1 Rename `ObserverPipeline` to the public `Observer` class with `init(dataDirectory:defaults:)`, `start()`, `shutdown()`, `status`, `onStatusChange`, `setPaused(_:)`, `setRecordingOptions(_:)`, `requestPermission(_:)` and `Observer.dataDirectory`.
  - Add the public `RecordingOptions`, `Permission`, `PermissionState` and `ObserverStatus` types, mapped to the inner types.
  - The database, the snapshots and the settings use the given directory and defaults.
  - `start()` does nothing after its first call, and `shutdown()` does nothing after its first call.
  - Add an `ObserverKitTests` target that uses plain `import ObserverKit`, a temporary directory and a fresh `UserDefaults` suite, and never calls `start()`.
  - `observer-probe observer` drives the observer only through the door: it prints `status` and calls `setPaused(_:)`, `setRecordingOptions(_:)` and `requestPermission(_:)`, with no status or browser-check logic of its own.
  - Remove the `package enum ObserverCore` and `ObserverMac` namespaces: they hide the module names, so `ObserverCore.Permission` can't be written.

  Verify with interface tests for these scenarios: creating with no permissions succeeds, an unwritable directory throws, shutting down twice returns at once, and `Observer.dataDirectory` is readable before any observer exists.
- [x] 2.2 Move `ObserverSettings` into `ObserverCore`. It loads and saves the pause state and all five recording options, and reads `excludedApps`, from the given defaults, without registering anything in the host's domain. `SystemState` keeps its `askedPermission.*` keys in the same defaults. `setPaused(_:)` and `setRecordingOptions(_:)` persist the change, apply it without a restart and announce the new status. Verify:
  - with interface tests: the option defaults; pause and options survive a new observer; each change calls `onStatusChange` exactly once;
  - with `ObserverSettingsTests`: an `excludedApps` value in the suite replaces the built-in list. The door can't observe the list without `start()`.
- [x] 2.3 Make `RecorderCore` the only place that decides about the recording options:
  - It derives `InputDemand` (mouse moves; clipboard off, events only, or with content), and the `Recorder` publishes it to an `InputDemandSignal`.
  - `InputTap` always taps mouse moves and drops them in its callback while moves are off.
  - `ClipboardMonitor` is always created and started with the other inputs. While clipboard is off it only advances its watermark. It never reads the pasteboard string while content is off.
  - Turning clipboard back on reseeds the monitor as a fresh start does: `InputDemandSignal` counts off-to-on switches, and the first poll tick after one moves both the poll watermark and `ClipboardGate` to the current change count. `start()` seeds both the same way.
  - `Observer` reads no recording option.

  Verify:
  - `RecorderCoreTests` cover the demand for each option combination; `ClipboardGateTests` and `InputDemandSignalTests` cover reseeding and counting switches.
  - `grep -n "captureClipboard\|captureMouseMove" Sources/ObserverKit Sources/ObserverMac` shows only the `RecordingOptions` mapping in `ObserverTypes.swift`.
  - By hand with `observer-probe observer`: turning mouse moves on records `move` rows, turning clipboard on records the next copy, and a copy made while clipboard was off is not recorded later.
- [x] 2.4 Add `TypingSignal`. `InputTap` writes it on every key-down, `CaptureLoop` reads it for the visual check's 6 s quiet window, and `lastKeyDownAt` is gone from `RecorderCore`, `RecordingSignals` and `CaptureLoop.next`. Verify that `TypingSignal` tests cover the quiet window and that the updated `CaptureLoopTests`, `VisualChangeProbeTests` and `RecorderCoreTests` pass.
- [x] 2.5 Build the status in one place:
  - The 3 s permission re-check also refreshes the browser-check state, off the main thread and without prompting, and the Screen Recording relaunch flag. A slow browser query never overwrites a newer answer.
  - `onStatusChange` runs on the main actor, only when the status differs from the last one announced.
  - `requestPermission` re-checks the permissions first and does nothing for a granted permission. For the browser check it asks each running Chrome-based browser that hasn't granted Automation, off the main thread, and then announces the new status.
  - Nothing is announced or requested after `shutdown()`.

  Verify:
  - Core tests cover building the status and announcing it only on a change.
  - By hand with `observer-probe observer`: with Chrome running, requesting the browser check shows the macOS prompt and the status turns granted after you allow it. Quitting Chrome turns it unavailable within 3 s. Granting Accessibility while running is announced within 3 s.
- [x] 2.6 Make `PrivacyPolicy.allowsFrame` reject the host process's pid, so no frame is stored while the host app is focused, while its focus, typing, scroll and clipboard events are still recorded. Verify that `PrivacyPolicyTests` cover own-pid frames, and that own-pid clicks and focus events still pass.
- [x] 2.7 Rewrite the README around the library and update the `openspec/config.yaml` project context to describe ObserverKit.
  - Cover the door, the three-line quick start, and every option and permission with what happens without it.
  - Say what the host app must include: usage descriptions, the Apple Events entitlement, a stable bundle ID and signing team, and `shutdown()` on quit.
  - Settings now live in the host's defaults domain.
  - Explain the `observer-probe` modes.
  - Remove the Build and Menu sections.

  Verify that an interface test contains the README's quick start verbatim and compiles.

## 3. Data views

- [x] 3.1 Add migration `v2_activity_views`. It creates `activity_events`, `activity_frames` and `activity_frame_search` from one shared definition that later migrations reuse to rebuild them. Verify:
  - `AppDatabaseTests` list the three applied migrations;
  - each view's `PRAGMA table_info` matches a column list frozen in the test;
  - reopening a database keeps its rows and runs no migration twice.
- [x] 3.2 Test the views' values with rows written through `EventWriter`, and verify each case below:
  - every `kind`, with `text` null for `app_switch` and `window_focus`;
  - `clipboard_action` `copy`, `cut`, `paste` and `changed`, and clipboard `text` null when content is off;
  - `mouse_button` `left` and `right`;
  - `modifiers` null on clipboard rows;
  - `occurred_at` and `captured_at` as UTC ISO-8601 with milliseconds;
  - `screenshot_path` absolute, or null without a snapshot;
  - `frame_id` null until its frame is stored and unchanged afterwards;
  - `id` order across a typing burst stamped before earlier rows;
  - `activity_frame_search`: MATCH with `rank` ordering, the query plan using the FTS index, and no rows for frames without text.
- [x] 3.3 Add interface tests that open the observer's `db.sqlite` read-only through the system `SQLite3` module. Verify that the three views' `PRAGMA table_info` columns match the spec in order, and that the spec's search query runs on the read-only connection.
- [x] 3.4 Rewrite the README's Data section around the views:
  - every column's meaning, whether it can be null, and its format;
  - how soon rows appear: events within about 1 s, typing bursts after 300 ms without a keystroke, scroll gestures after a 400 ms gap or 1 s of scrolling;
  - polling by `id`;
  - the rule that views only gain columns;
  - the raw tables are private;
  - example queries that use only the views.

  Verify by running each example query with `sqlite3 -readonly` against a database recorded with `observer-probe observer`.

## 4. Capture sequence in the loop

- [x] 4.1 Move `WindowText`, `WindowTextResult` and `withDeadline` into `ObserverCore`, and define the `CaptureIO` and `CaptureShot` protocols. Verify that `swift build` and `swift test` pass.
- [x] 4.2 Make `CaptureLoop` an actor that runs the poll loop, the visual check and the whole capture sequence against `CaptureIO` with an injected clock, holding today's decision struct, renamed `CaptureDecisions`, as its only caller. Replace `CaptureEngine` with the `MacCaptureIO` adapter. Verify with fake-I/O tests:
  - a deduped capture takes no screenshot;
  - an app change settles before its fresh screenshot;
  - unknown exclusions store the frame without pixels;
  - a capture that becomes paused or private before the insert writes nothing;
  - deduped and discarded captures link their events to the last stored frame;
  - a timed-out capture never writes;
  - backoff starts after 3 failures.
- [x] 4.3 Check by hand with `observer-probe observer` that frames are still stored for `app_switch`, `window_focus`, `click`, `typing_pause`, `visual_change` and `idle`, with `hybrid` text and JPEGs, and that events still link to their frames.

## 5. Integration

- [ ] 5.1 Verify that `swift build` has no warnings, that `swift test` and `openspec validate observer-kit-library --strict` pass, and that a full `observer-probe observer` session works: pause and resume, each option toggle, and a Chrome incognito window producing no frames.

## Workflow follow-up

- Sync the delta specs into `openspec/specs` and archive the change after review.
