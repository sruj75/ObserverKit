# Spec Delta

## Purpose

The menu bar application that hosts the observation engine: how it launches, asks for and reports macOS permissions, and gives the user control over recording.

## ADDED Requirements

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

### Requirement: Partial-permission operation
The app SHALL record whatever its granted permissions allow: without Accessibility it records only `app_switch` events; without Input Monitoring it records no click, text, or scroll events; without Screen Recording it stores frames without screenshots or OCR.

#### Scenario: Only Accessibility granted
- **WHEN** Accessibility is granted but Input Monitoring and Screen Recording are not
- **THEN** `app_switch` and `window_focus` events and text-only frames are recorded, and no `click` events

### Requirement: User controls
The menu SHALL provide: Pause/Resume recording, a "Record typed text" toggle, "Open Data Folder", and Quit.

#### Scenario: Pause from the menu
- **WHEN** the user chooses Pause
- **THEN** the icon shows the paused state and recording stops immediately

### Requirement: Recording summary
The menu SHALL show today's count of stored frames and UI events, refreshed while the menu is open.

#### Scenario: Viewing counts
- **WHEN** the user opens the menu after a minute of activity
- **THEN** it shows non-zero counts for frames and events

### Requirement: Clean shutdown
On quit, the app SHALL stop input observation before flushing buffered events, and SHALL leave no event tap or Accessibility observer installed.

#### Scenario: Quit
- **WHEN** the user chooses Quit while typing a burst
- **THEN** the burst is written and the process exits without leaving input hooks behind
