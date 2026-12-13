# Proposal

## Why

The recorder will become the sensor for a desktop app. Today the recorder is welded to its own menu bar app, and about 470 pieces of it are visible to outside code, so anything built on top could depend on anything inside. The recorder needs to become a black box with two small doors before the app and its agent are built on it, while the only code that uses it is about to be deleted.

## What Changes

- **ObserverKit library.** The recorder becomes a Swift library product, `ObserverKit`. A Swift app shell links it and drives its onboarding through it. The modules inside (`ObserverCore`, `ObserverMac`) are hidden from code outside the package.
- **Control door: 8 items.** `Observer()`, `start()`, `shutdown()`, `status`, `onStatusChange`, `setPaused(_:)`, `setRecordingOptions(_:)`, `requestPermission(_:)`, and `Observer.dataDirectory`. `setRecordingOptions(_:)` takes one small public struct covering typed text, keystrokes, mouse moves, clipboard and clipboard content, so the app can offer a "what to record" screen. The Chrome-based browser private-window check becomes one more `Permission` case instead of its own calls.
- **Data door: read-only SQL views.** A new migration creates the views `activity_frames` and `activity_events`, plus a view for full-text search over screen text. They expose only columns we promise to keep, with clear names. Other code opens `db.sqlite` read-only, queries only the views, and may poll every 1 to 2 seconds. Only ObserverKit writes to the database. A view may only gain columns, and any migration that changes `frames` or `ui_events` must rebuild the views with the same columns.
- **The raw tables become private.** `frames`, `ui_events`, `frames_fts`, their indexes, triggers and internal columns (such as `content_hash` and `relative_ms`) may change without notice.
- **BREAKING: the menu bar app is deleted.** This removes `AppDelegate`, `MenuBarController`, `main.swift`, `scripts/build-app.sh`, `Resources/Info.plist`, `Resources/NeuroprodObserver.entitlements`, and the menu-only `MenuStatus`, `RecordingIndicator` and `PermissionRowState`. Nothing in the repo runs the recorder for a user any more. The `--probe` tool stays as a developer-only executable.
- **BREAKING: settings change.** "Record typed text" is no longer the only setting the user can change. All five recording options are set through `setRecordingOptions(_:)` and persisted by ObserverKit. The "today's counts" summary is dropped: the app can count rows in the views itself.
- **"Observer excludes itself" now means the host app.** The process that links ObserverKit is never recorded: its clicks are dropped and its windows never appear in frames.
- **Three internal fixes, no behavior change:**
  1. Only `RecorderCore` decides about the clipboard settings. `ObserverPipeline` no longer checks `captureClipboard` or `captureClipboardContent` as well.
  2. One "the user is typing" signal replaces `lastKeyDownAt` being passed from `RecorderCore` through `Recorder`, `RecordingSignals` and `CaptureEngine` to `CaptureLoop`.
  3. `CaptureLoop` runs the whole capture sequence itself and calls the I/O through a small interface, instead of `CaptureEngine` having to call its steps in the right order. This is the last step of the work and lands on its own, after the move is done and tested, so a breakage can be traced to either the move or the refactor.
- **Interface tests.** A test target that can see only the ObserverKit door checks the controls without macOS permissions, and checks each view's name and columns with `PRAGMA table_info`.
- **README.** It documents the door, what the host app must include, and every view column: its meaning, whether it can be empty, its format (UTC ISO-8601 with milliseconds), and how soon a row appears.
- **No MCP server or query helpers.** The library records the data and publishes the views. That's all.

## Capabilities

### New Capabilities
- `recording-control`: the ObserverKit control door. It covers starting, stopping and pausing, status and status changes, permission requests (including the browser private-window check), recording options and where they persist, the data directory, and clean shutdown.
- `activity-views`: the public read contract on `db.sqlite`. It covers the views and their columns, full-text search, read-only access and polling, how soon rows appear, and the rule that views only gain columns.

### Modified Capabilities
- `activity-storage`: outside readers use the views, not the raw tables. The raw tables, `frames_fts` and their columns become internal, and a requirement is added that every migration keeps the views' columns.
- `capture-privacy`: "Observer excludes itself" applies to the host app process that links ObserverKit, not to a menu bar item.
- `ui-event-capture`: the click-dropping scenario for the observer's own menu is restated for the host app.
- `observer-app`: **removed**. What survives moves into `recording-control`: auto-start honouring a persisted pause, permission status without a restart, the browser-check permission, partial-permission operation, persisted settings, and clean shutdown. The menu, Dock and summary requirements are deleted.

## Impact

- **Code:**
  - `Sources/NeuroprodObserver/Pipeline/*` moves into a new `ObserverKit` target, and `ObserverPipeline` becomes `Observer`.
  - `Sources/NeuroprodObserver/App/*` and `main.swift` are deleted, and `AdapterProbe` becomes a small `observer-probe` executable.
  - In `ObserverCore` and `ObserverMac`, `public` changes to `package`, except the few types the door uses.
  - `AppDatabase` gets a migration that adds the views.
- **Package:** `Package.swift` swaps the `NeuroprodObserver` executable product for an `ObserverKit` library product, plus a developer probe executable. GRDB stays.
- **Tests:** the 27 existing `ObserverCoreTests` files keep testing the insides. New `ObserverKitTests` use only the public door.
- **Permissions:** macOS grants Accessibility, Input Monitoring, Screen Recording and Automation to the host app, not to the library. The host app must include the usage descriptions and the Apple Events entitlement.
- **Settings storage:** settings move into the host app's `UserDefaults` domain, so values written under the old app's bundle ID don't carry over.
- **Docs:** the README "Menu" section is removed, and the "Data" section is rewritten around the views. The `openspec/config.yaml` project context, which still says "menu bar app", is updated to describe ObserverKit.
