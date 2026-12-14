# recording-control Specification

## Purpose

The control door of ObserverKit: how a host app creates, starts, pauses and stops the recorder, sees and requests the permissions it needs, chooses what is recorded, and finds where the data lives. Everything else about the recorder stays hidden behind it.

## Requirements

### Requirement: Small public interface
Code outside the library SHALL be able to reach only the control door: create an observer, start it, shut it down, read its status, be told when the status changes, pause or resume it, set its recording options, request a permission, and get its data directory, plus the value types those use. Recorder internals SHALL NOT be reachable from outside the library.

#### Scenario: Using an internal type from the host app
- **WHEN** host app code refers to a recorder internal, such as the event writer or the capture loop
- **THEN** the host app does not compile

### Requirement: Creating an observer
Creating an observer SHALL open or create the database in the data directory and apply pending migrations. It SHALL fail only when the database cannot be opened or migrated. Missing permissions SHALL NOT make it fail.

#### Scenario: No permissions granted
- **WHEN** the host app creates an observer with no macOS permissions granted
- **THEN** creation succeeds and the status reports every permission as not granted

#### Scenario: Unwritable data directory
- **WHEN** the data directory cannot be created or written
- **THEN** creation fails with an error and nothing is recorded

### Requirement: Recording starts on start
Starting the observer SHALL begin recording with whatever permissions are granted, unless recording was paused when the observer last shut down, in which case it SHALL stay paused. Starting SHALL NOT fail.

#### Scenario: Relaunch after pause
- **WHEN** the user pauses recording, the host app quits, and the host app starts a new observer
- **THEN** the status reports paused and no events or frames are written

#### Scenario: Starting twice
- **WHEN** the host app calls start a second time
- **THEN** nothing changes and no second set of input hooks is installed

### Requirement: Partial-permission operation
The observer SHALL record whatever its granted permissions allow. Without Accessibility it SHALL record no events and store no frames. Without Screen Recording it SHALL store frames without screenshots or OCR. Input Monitoring SHALL be reported as granted once the input tap can be created, which an Accessibility-trusted process can do.

#### Scenario: Accessibility missing
- **WHEN** Accessibility is not granted
- **THEN** no events and no frames are written, and recording starts within 3 seconds of the user granting it

#### Scenario: Only Accessibility granted
- **WHEN** Accessibility is granted but Input Monitoring and Screen Recording are not
- **THEN** `app_switch`, `window_focus`, `click`, `text` and `scroll` events and frames without screenshots are recorded

### Requirement: Status
The observer's status SHALL report whether recording is paused, the current recording options, whether each of Accessibility, Input Monitoring and Screen Recording is granted, the state of the browser private-window check, and whether Screen Recording is granted but needs the host app to relaunch before it takes effect.

#### Scenario: Screen Recording granted while running
- **WHEN** the user grants Screen Recording while the host app runs and macOS still finds no displays
- **THEN** the status reports Screen Recording granted and a relaunch needed

### Requirement: Status changes are announced
The observer SHALL notify the host app on the main thread whenever its status changes: on pause or resume, on a recording-options change, and within 3 seconds of a permission being granted or revoked in System Settings, without a restart.

#### Scenario: Granting Accessibility during onboarding
- **WHEN** the host app's onboarding shows Accessibility as missing and the user grants it in System Settings
- **THEN** within 3 seconds the host app is notified and the status reports Accessibility granted

### Requirement: Requesting a permission
Requesting Accessibility, Input Monitoring or Screen Recording SHALL show the macOS prompt for it when macOS still allows one, and otherwise open its pane in System Settings. Requesting a permission already granted SHALL do nothing.

#### Scenario: Requesting Screen Recording
- **WHEN** the host app requests Screen Recording and it is not granted
- **THEN** macOS asks the user, or the Screen Recording pane in System Settings opens

### Requirement: Browser private-window check permission
The browser private-window check SHALL be a permission like the others. Its state SHALL be one of: allowed for every running Chrome-based browser, needs permission, or unavailable because no Chrome-based browser is running. Requesting it SHALL ask macOS for Automation permission for each running Chrome-based browser that has not granted it. The observer SHALL NOT request Automation permission at any other time.

#### Scenario: Allowing the check
- **WHEN** Chrome is running without Automation permission and the host app requests the browser check
- **THEN** macOS asks whether the host app may control Google Chrome, and after the user allows it the status reports the check as allowed

#### Scenario: No browser running
- **WHEN** no Chrome-based browser is running
- **THEN** the status reports the check as unavailable, and requesting it shows no prompt

### Requirement: Pausing
Pausing SHALL stop recording immediately, and resuming SHALL start it again. The paused state SHALL persist across launches.

#### Scenario: Pause from the host app
- **WHEN** the host app pauses the observer
- **THEN** the status reports paused, the host app is notified, and no events or frames are written until it resumes

### Requirement: Recording options
The recording options SHALL be: typed text (default on), keystrokes (default off), mouse moves (default off), clipboard (default on) and clipboard content (default on). The host app SHALL set them all at once. A change SHALL apply to activity after it, without a restart, and SHALL persist across launches.

#### Scenario: Turning on mouse moves at runtime
- **WHEN** the host app turns mouse moves on while recording
- **THEN** `move` events are recorded for mouse movement after the change

#### Scenario: Turning clipboard on at runtime
- **WHEN** the observer started with clipboard recording off and the host app turns it on
- **THEN** the next copy is recorded as a `clipboard` event without a restart

#### Scenario: Options survive a relaunch
- **WHEN** the host app turns typed text off, quits, and starts a new observer
- **THEN** the status reports typed text off and no `text` events are recorded

### Requirement: Settings storage
The paused state and the recording options SHALL be stored in the host app's user defaults. The excluded-app list SHALL be read from the host app's user defaults key `excludedApps` when the observer is created, defaulting to the built-in list.

#### Scenario: Changing the excluded apps
- **WHEN** the user runs `defaults write <host bundle id> excludedApps -array Slack` and the host app starts a new observer
- **THEN** Slack is excluded and the built-in password managers are not

### Requirement: Data directory
The observer SHALL report its data directory, the folder holding `db.sqlite` and the screenshots, without being created first.

#### Scenario: Finding the database before onboarding
- **WHEN** the host app reads the data directory before creating an observer
- **THEN** it gets the folder where `db.sqlite` is or will be created

### Requirement: Clean shutdown
Shutting down SHALL stop input observation before writing buffered events, write the open typing burst and scroll gesture, and leave no event tap or Accessibility observer installed. Shutting down more than once SHALL do nothing after the first.

#### Scenario: Quit while typing
- **WHEN** the host app shuts the observer down while the user is mid-burst
- **THEN** the burst is written and no input hooks remain afterwards

#### Scenario: Shutting down twice
- **WHEN** the host app calls shutdown twice
- **THEN** the second call returns without doing anything
