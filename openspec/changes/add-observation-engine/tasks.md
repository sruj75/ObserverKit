# Tasks

## 1. Package scaffolding

- [ ] 1.1 Create `Package.swift` (swift-tools 6.0, macOS 14, Swift 6 mode) with targets `ObserverCore`, `ObserverMac`, executable `NeuroprodObserver`, test target `ObserverCoreTests`, and the GRDB.swift 7.x dependency on `ObserverCore`; verify `swift build` succeeds and `swift test` runs an empty placeholder test
- [ ] 1.2 Add `.gitignore` entries for `.build/` and `build/`; verify `git status` shows no build artifacts after a build

## 2. Core model and aggregation (ObserverCore)

- [ ] 2.1 Add `UIEvent` (event types `click`, `text`, `scroll`, `app_switch`, `window_focus`; token, session id, relative ms, app/window/url, element context), `ElementContext` with `bounds` JSON encoding, and `Modifiers` bitmask (1 shift, 2 ctrl, 4 opt, 8 cmd, 16 caps, 32 fn); verify unit tests cover the modifier mapping and bounds JSON `{"x","y","width","height"}`
- [ ] 2.2 Implement `TextBuffer` (backspace pops, burst split on app/window change keeping start attribution, 300 ms idle flush via injected clock, `discard()`); verify tests for "helo⌫lo" → "hello", window-change split, and idle flush
- [ ] 2.3 Implement `ScrollBuffer` (400 ms gap, 1 s max burst, split on pid/app/window change, summed deltas, start position, `discard()`); verify tests for single flick → one event, 2.5 s scroll → three events, target change split
- [ ] 2.4 Implement text-character filtering (Return → `\n`, Tab → `\t`, drop control chars, U+F700–U+F8FF, Cmd/Ctrl chords); verify unit tests for each case including Cmd+S

## 3. Privacy policy (ObserverCore)

- [ ] 3.1 Implement `PrivacyPolicy`: excluded-app case-insensitive substring match with the default list, private-browsing title detection (Incognito, InPrivate, Private Browsing, "- Private", plus common localizations), password-field detection by role/name, and own-bundle exclusion; verify unit tests for each rule and for non-matching lookalikes

## 4. Capture decisions (ObserverCore)

- [ ] 4.1 Add `CaptureTrigger` with screenpipe's `capture_trigger` names and hard/soft classification; verify a test asserts the exact string for each case
- [ ] 4.2 Implement `CaptureScheduler.decide` (200 ms debounce, 1.5 s `typing_pause` floor with deferral, hard-checkpoint bypass) and `shouldStore` (hash dedup, hard-checkpoint bypass, 30 s forced store), plus trigger-burst merging (last checkpoint wins, tokens unioned); verify tests for every frame-capture spec scenario on rate limits and dedup using a fake clock
- [ ] 4.3 Implement `ContentHash` (FNV-1a 64 → Int64) and `TextQuality.isThin` (<100 chars or <30% non-control chars); verify tests with known FNV vectors and thin/rich samples

## 5. Storage (ObserverCore)

- [ ] 5.1 Implement `AppDatabase` with GRDB `DatabasePool` (WAL, busy_timeout 5 s) and named migrations creating `frames`, `frames_fts` (external content + `frames_ai/_ad/_au` triggers), `ui_events`, and all spec indexes; verify tests open a temp DB twice (no re-run), and compare `PRAGMA table_info` against the spec column lists
- [ ] 5.2 Verify FTS behavior in tests: insert indexes non-empty `full_text` only, update re-indexes, delete removes from `frames_fts MATCH` results
- [ ] 5.3 Implement `EventWriter` actor (buffer, flush at 100 events or 1 s, one transaction per flush, retry with 1000-event cap, `shutdown()` flush, token→rowid map of last 1000); verify tests for size/time flush, shutdown flush, and retry after a forced failure
- [ ] 5.4 Implement `SnapshotStore` (path `snapshots/YYYY-MM-DD/<epoch_ms>_m<displayID>.jpg`) and `EventWriter.insertFrame` (flush events, insert frame, link `frame_id` for trigger tokens, delete JPEG on insert failure); verify tests for frame linking and orphan cleanup
- [ ] 5.5 Implement ISO-8601 UTC millisecond timestamp encoding and today's-count queries for the menu; verify tests for format and lexical ordering

## 6. macOS adapters (ObserverMac)

- [ ] 6.1 Implement `SystemState`: permission checks/requests and System Settings deep links, Secure Input check, lock/screensaver/sleep notifications published as a suspended flag; verify by building and logging state changes while locking the screen manually
- [ ] 6.2 Implement `InputTap`: listen-only tap for left/right/other mouse down, key down, scroll wheel on a dedicated run-loop thread, copying fields (location, button, click count, flags, target pid, unicode string, keycode, scroll deltas) into `RawInput`, re-enabling on `tapDisabledBy*`, clean `stop()`; verify a debug log of raw inputs while clicking/typing/scrolling
- [ ] 6.3 Implement the AX helper layer (serial "ax" queue, messaging timeouts 0.1 s/1 s, batched attribute reads, `AXManualAccessibility` for Electron pids, never `AXEnhancedUserInterface`); verify by building and reading attributes of the focused window in a debug log
- [ ] 6.4 Implement `FocusTracker`: NSWorkspace activation → app identity; AXObserver for focused/main window and title changes with re-attach on app change and removal on stop; browser URL via first `AXWebArea` `AXURL` within depth 12; verify debug log shows app/window/URL changes switching between Safari, Chrome, and Notes
- [ ] 6.5 Implement `ClickAttributor` (hit-test, pid cross-check, own-pid drop, 2 s age limit, AXWindow title via parent walk, naming fallback, value only for text inputs, truncation, bounds); verify debug log for clicks on a Mail/Finder button, an icon-only button, and a password field
- [ ] 6.6 Implement `WindowTextReader` (DFS depth 35 / 5000 nodes / 250 ms, skipped roles incl. `AXSecureTextField`, text extraction rules, control vs content char counts, focused window frame); verify debug output for a Notes document and that a filled password field's value is absent
- [ ] 6.7 Implement `ScreenCapturer` (display from focused window or cursor, cached `SCShareableContent`, filter excluding own app and excluded apps, ≤1920 px wide, JPEG q0.8) and `TextRecognizer` (Vision accurate, crop to window rect); verify a debug capture writes a JPEG ≤1920 px and OCR returns text from a Terminal window

## 7. Recording pipeline (NeuroprodObserver)

- [ ] 7.1 Implement `Recorder` actor: recording gate (user pause + system suspend), session id/relative ms, privacy gating per spec, routing raw input through buffers to events and triggers, buffer discard on gate close, new session + `app_switch` checkpoint on reopen
- [ ] 7.2 Implement `CaptureEngine` actor: trigger stream with burst merge, deferred and 30 s idle timers, text read → hash → scheduler → screenshot → OCR if thin → gate re-check → `insertFrame` with `text_source`/`full_text`, degraded mode without Screen Recording
- [ ] 7.3 Wire startup/shutdown: start each subsystem when its permission is present (3 s re-check), and on quit stop tap and observers before `EventWriter.shutdown()`; verify by quitting mid-typing and finding the burst in `ui_events`

## 8. Menu bar app (NeuroprodObserver)

- [ ] 8.1 Implement `AppDelegate` + `MenuBarController` with accessory activation policy, status icon for recording/paused/missing-permission, Pause/Resume, "Record typed text" toggle, permission rows with open-settings actions, today's frame/event counts, Open Data Folder, Quit; settings persisted in `UserDefaults`; verify each control manually from the menu
- [ ] 8.2 Add `Resources/Info.plist` (LSUIElement, bundle id `com.neuroprod.observer`, LSMinimumSystemVersion 14.0) and `scripts/build-app.sh` (release build, assemble `build/Neuroprod Observer.app`, sign with `$SIGN_IDENTITY` or first Developer ID/Apple Development identity else ad-hoc, hardened runtime, print which); verify `codesign --verify --deep --strict` passes and the app launches with no Dock icon
- [ ] 8.3 Write `README.md` covering build, permissions, data location, schema overview, example `sqlite3` queries, and privacy behavior; verify the documented build command and queries run as written

## 9. End-to-end verification

- [ ] 9.1 With all permissions granted, run the app and verify via `sqlite3` that: app switches, window focus changes, clicks with element names, typing bursts, and scroll gestures appear in `ui_events`; frames appear with expected `capture_trigger` values, JPEGs exist, and `frame_id` links are set
- [ ] 9.2 Verify privacy end-to-end: no rows during pause or screen lock; no text/frames in 1Password-like excluded app and an Incognito window; password-field click redacted; no `text` rows with Secure Keyboard Entry on in Terminal; no `text` rows with the toggle off
- [ ] 9.3 Verify degraded modes: without Screen Recording frames have null `snapshot_path`; without Input Monitoring no click/text/scroll rows; a Terminal frame has `text_source` "ocr" or "hybrid"; and `sqlite3` can read the DB while recording

## Workflow follow-up

- Run `openspec validate add-observation-engine --strict` before review.
- Archive the change after implementation is verified and reviewed.
