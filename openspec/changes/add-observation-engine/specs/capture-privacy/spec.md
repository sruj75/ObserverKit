# Spec Delta

## Purpose

Defines what the observer must never record and how pausing, screen lock, exclusions, and secure input suppress both UI events and frames, so privacy holds regardless of which capture path is involved.

## ADDED Requirements

### Requirement: Local-only data
All captured data SHALL be stored only on the local machine. The system SHALL NOT send captured data, or any derivative of it, over the network.

#### Scenario: No network use
- **WHEN** the observer records for an hour
- **THEN** it opens no network connections carrying captured data

### Requirement: Excluded apps
The system SHALL maintain a list of excluded apps, matched case-insensitively by substring of the app name, defaulting to: 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Passwords. While an excluded app is focused, the system SHALL record no `text` or `scroll` events and no frames, and SHALL record no `click` events targeting an excluded app's windows.

#### Scenario: Typing in a password manager
- **WHEN** the user focuses 1Password and types a master password
- **THEN** no `text` event and no frame is recorded for that period

#### Scenario: Clicking into an excluded app
- **WHEN** the user clicks a window belonging to Bitwarden
- **THEN** no `click` event is recorded for that click

### Requirement: Excluded app switch
Switching to an excluded app SHALL record an `app_switch` event with the app name only, and SHALL NOT record a frame, window title, or URL.

#### Scenario: Switching into an excluded app
- **WHEN** the user switches to Keychain Access
- **THEN** an `app_switch` row is written with `text_content` "Keychain Access", null `window_title`, and no frame

### Requirement: Private browsing windows
Windows whose title indicates private browsing (for example containing "Incognito", "InPrivate", "Private Browsing", or ending in "- Private") SHALL be treated like excluded apps: no clicks, text, scrolls, frames, titles, or URLs.

#### Scenario: Incognito window
- **WHEN** the user types in a Chrome window titled "New Tab - Google Chrome (Incognito)"
- **THEN** no `text` event and no frame is recorded

### Requirement: Password fields
Clicks on password fields (secure text fields, or elements whose role or name indicates password, passcode, PIN, secret, or API key) SHALL be recorded with `element_name` "[password field]" and no value or description. Password field contents SHALL never appear in frame text.

#### Scenario: Clicking a login password box
- **WHEN** the user clicks a password input on a login page
- **THEN** the `click` row has `element_name` "[password field]" and null `element_value`

#### Scenario: Frame of a login form
- **WHEN** a frame is captured of a form with a filled password field
- **THEN** the password field's contents are not in `accessibility_text`

### Requirement: Secure input
While macOS Secure Event Input is active, the system SHALL record no `text` events, and any partially buffered typing burst SHALL be discarded.

#### Scenario: Terminal secure keyboard entry
- **WHEN** Secure Keyboard Entry is enabled in Terminal and the user types
- **THEN** no `text` event is recorded

### Requirement: Typed-text toggle
Typed-text recording SHALL be on by default and SHALL be switchable off by the user. When off, no `text` events SHALL be recorded and `typing_pause` captures SHALL still be requested. The setting SHALL persist across restarts.

#### Scenario: Turning typed text off
- **WHEN** the user disables typed-text recording and types a sentence
- **THEN** no `text` row is written

### Requirement: Pause
When the user pauses recording, the system SHALL record no UI events and no frames until resumed, and SHALL discard any buffered typing or scroll data from before the pause that has not been written.

#### Scenario: Paused typing
- **WHEN** the user pauses recording and then types, clicks, and switches apps
- **THEN** no `ui_events` or `frames` rows are written with timestamps in the paused period

### Requirement: Screen lock and sleep
The system SHALL stop recording while the screen is locked, the screensaver is running, or the system is asleep, and resume automatically afterwards unless the user had paused.

#### Scenario: Locking the screen
- **WHEN** the user locks the screen for 10 minutes
- **THEN** no frames with trigger "idle" are stored during those 10 minutes

### Requirement: Observer excludes itself
The system SHALL never record events targeting its own windows or menus, and SHALL never capture its own UI into frames.

#### Scenario: Opening the observer menu
- **WHEN** the user opens the observer's menu bar menu
- **THEN** no `click` or `app_switch` event names Neuroprod Observer
