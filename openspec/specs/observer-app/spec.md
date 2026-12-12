# observer-app Specification

## Purpose

The menu bar application that hosts the observation engine: how it launches, asks for and reports macOS permissions, and gives the user control over recording.

## Requirements

### Requirement: Menu bar only
The app SHALL run as a menu bar item with no Dock icon and no main window, showing an icon that distinguishes recording, paused, and missing-permission states.

#### Scenario: Launch
- **WHEN** the user launches the app
- **THEN** a menu bar icon appears and no Dock icon appears

### Requirement: Recording starts automatically
On launch, the app SHALL start recording automatically with whatever permissions are granted, unless the user had paused it before quitting.

#### Scenario: Relaunch after pause
- **WHEN** the user pauses recording, quits, and relaunches
- **THEN** the app starts in the paused state

### Requirement: Permission status
The menu SHALL show the status of Accessibility, Input Monitoring, and Screen Recording permissions, each with an action that opens the matching System Settings pane when not granted. Status SHALL refresh without restarting the app.

#### Scenario: Granting Accessibility
- **WHEN** Accessibility is not granted and the user grants it in System Settings
- **THEN** within a few seconds the menu shows it as granted and click attribution and frame text start working

### Requirement: Browser private-window check permission
The menu SHALL show a "Private-window check for Chrome-based browsers" row that reports whether Automation permission is granted for the running Chrome-based browsers, with an action that requests it. The app SHALL NOT request Automation permission from anywhere else.

Screenpipe parity: like screenpipe's `enhanced_incognito_detection`, the browser query is off until the user opts in.

#### Scenario: Allowing the check
- **WHEN** the user chooses the row's action while Chrome is running
- **THEN** macOS asks whether Neuroprod Observer may control Google Chrome, and after the user allows it the row shows it as granted

### Requirement: Partial-permission operation
The app SHALL record whatever its granted permissions allow: without Accessibility it records no UI events and stores no frames; without Screen Recording it stores frames without screenshots or OCR. Input Monitoring is not needed once Accessibility is granted, since macOS lets an Accessibility-trusted app create the input tap; its menu row then shows granted.

Screenpipe parity: its recorder (`start_internal`) and its macOS screenshots require Accessibility.

#### Scenario: Accessibility missing
- **WHEN** Accessibility is not granted
- **THEN** no `ui_events` rows and no frames are written, and recording starts within 3 seconds of the user granting it

#### Scenario: Only Accessibility granted
- **WHEN** Accessibility is granted but Input Monitoring and Screen Recording are not
- **THEN** `app_switch`, `window_focus`, `click`, `text` and `scroll` events and text-only frames are recorded

### Requirement: User controls
The menu SHALL provide: Pause/Resume recording, a "Record typed text" toggle, "Open Data Folder", and Quit.

#### Scenario: Pause from the menu
- **WHEN** the user chooses Pause
- **THEN** the icon shows the paused state and recording stops immediately

### Requirement: Capture settings
The app SHALL persist these settings in `UserDefaults` with screenpipe's defaults: `recordTypedText` on, `captureKeystrokes` off, `captureMouseMove` off, `captureClipboard` on, `captureClipboardContent` on. Settings other than "Record typed text" SHALL be changeable with `defaults write` and take effect without reinstalling.

#### Scenario: Enabling key recording
- **WHEN** the user runs `defaults write com.neuroprod.observer captureKeystrokes -bool true` and relaunches
- **THEN** shortcut keystrokes are recorded as `key` rows

### Requirement: Recording summary
The menu SHALL show the count of frames and UI events stored since local midnight, refreshed while the menu is open.

#### Scenario: Viewing counts
- **WHEN** the user opens the menu after a minute of activity
- **THEN** it shows non-zero counts for frames and events

### Requirement: Clean shutdown
On quit, the app SHALL stop input observation before flushing buffered events, and SHALL leave no event tap or Accessibility observer installed.

#### Scenario: Quit
- **WHEN** the user chooses Quit while typing a burst
- **THEN** the burst is written and the process exits without leaving input hooks behind
