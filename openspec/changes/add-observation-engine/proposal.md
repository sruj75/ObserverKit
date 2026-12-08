# Proposal

## Why

We want a local record of what the user actually does on their Mac — which app and window they are in, what they click, what they type, what they scroll past, and what is on screen — stored as meaningful, queryable rows rather than raw input. screenpipe already solved the hard parts of this on macOS (event-driven capture, Accessibility-based click attribution, typing bursts, dedup, privacy filters), so v1 rebuilds the smallest useful slice of its design as a native Swift menu bar app, keeping its data model so we can grow toward its full engine later.

## What Changes

- New native macOS menu bar app (no Dock icon), "Neuroprod Observer", built as a Swift package and wrapped into a signed `.app` by a script.
- Input observation: a listen-only `CGEventTap` plus Accessibility (`AXUIElement`, `AXObserver`), `NSWorkspace` notifications and the pasteboard turn raw input into semantic UI events, with screenpipe's event types and row semantics: `click` (attributed to the AX element under the pointer, with its ancestor chain), `text` (typing bursts), `scroll` (one row per gesture), `app_switch`, `window_focus`, `clipboard` (copy/cut/paste and pasteboard changes), plus opt-in `key` (shortcut keystrokes) and `move` (mouse movement), both off by default as in screenpipe.
- Event-driven screen capture: those events trigger frame captures (`app_switch`, `window_focus`, `click`, `typing_pause`, `scroll_stop`, `key_press`, `clipboard`, `idle`, `manual`) with screenpipe's debounce, floor, and dedup rules. Each frame stores the focused window's Accessibility text and a JPEG screenshot from ScreenCaptureKit of the display hosting the focused window. When Accessibility text is thin, Apple Vision OCR fills in.
- Local SQLite storage (GRDB) using screenpipe's names: `frames`, `frames_fts`, `ui_events`. Screenshots are JPEG files on disk referenced by `frames.snapshot_path`.
- Privacy guarantees enforced in the capture path, following screenpipe's behavior unless noted in the `capture-privacy` spec: excluded apps never produce text, clicks, frames, or element values; password fields and macOS Secure Event Input never produce typed text or element values; private/incognito windows (detected by window identifier, by asking Chrome-based browsers when permitted, and by title) never produce clicks, frames, `window_focus` rows or URLs, while typing and other input in them is recorded as in screenpipe; clipboard content marked concealed by password managers is not stored; screenpipe's PII redaction (emails, card numbers, API keys, …) is applied to typed text, clipboard content, element values and ancestor labels before storage; pause and screen lock stop all recording; typed-text recording is on by default with a menu toggle.
- Menu bar UI: recording status, pause/resume, typed-text toggle, permission status with shortcuts to System Settings, open data folder, quit.

Out of scope for v1: audio, meetings, video encoding, cloud sync, search UI/API, `activity_ledger`, `elements` table, retention/cleanup, multi-monitor simultaneous capture, Windows/Linux support.

## Capabilities

### New Capabilities

- `ui-event-capture`: turning raw input, focus and clipboard changes into semantic `ui_events` rows (event types, attribution, aggregation rules), matching screenpipe's row semantics.
- `frame-capture`: event-driven capture of the focused display — triggers, debounce/dedup, Accessibility text extraction, OCR fallback, screenshot output.
- `capture-privacy`: what must never be recorded and how pausing, locking, and exclusions suppress capture across both event and frame paths.
- `activity-storage`: the on-disk data model — SQLite schema (`frames`, `frames_fts`, `ui_events`), snapshot file layout, write batching and durability.
- `observer-app`: the menu bar application shell — lifecycle, permission onboarding and status, user controls.

### Modified Capabilities

None (no existing specs).

## Impact

- New code: Swift package at repo root (`Package.swift`, `Sources/`, `Tests/`), bundling script and `Info.plist`/entitlements under `scripts/` / `Resources/`.
- New dependency: GRDB.swift (SQLite). System frameworks: AppKit, ApplicationServices (AX, CGEventTap), ScreenCaptureKit, Vision, CoreGraphics.
- Requires three user-granted macOS permissions: Accessibility, Input Monitoring, Screen Recording. Automation permission per Chrome-based browser is optional and enables the browser private-window check. Permissions are tied to the app's code signature, so builds are signed with a stable identity when one is available.
- Data written to `~/Library/Application Support/NeuroprodObserver/` (database + `snapshots/`). Nothing leaves the machine.
