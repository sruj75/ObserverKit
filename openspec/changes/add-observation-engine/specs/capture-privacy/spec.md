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
The system SHALL maintain a list of excluded apps, matched case-insensitively by substring of the app name, defaulting to: 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Passwords. While an excluded app is focused, the system SHALL record no `text`, `key`, `move`, `scroll` or `clipboard` events and no frames, and SHALL record no `click` events targeting an excluded app's windows.

#### Scenario: Typing in a password manager
- **WHEN** the user focuses 1Password and types a master password
- **THEN** no `text` event and no frame is recorded for that period

#### Scenario: Clicking into an excluded app
- **WHEN** the user clicks a window belonging to Bitwarden
- **THEN** no `click` event is recorded for that click

#### Scenario: Copying in an excluded app, then switching away
- **WHEN** the user presses Cmd+C in 1Password and switches to Safari before the next clipboard poll
- **THEN** no `clipboard` event is recorded for that copy

### Requirement: Excluded app switch
Switching to an excluded app SHALL record an `app_switch` event with the app name only, and SHALL NOT record a frame, window title, or URL.

#### Scenario: Switching into an excluded app
- **WHEN** the user switches to Keychain Access
- **THEN** an `app_switch` row is written with `text_content` "Keychain Access", null `window_title`, and no frame

### Requirement: Private browsing windows
Windows whose title indicates private browsing (for example containing "Incognito", "InPrivate", "Private Browsing", or ending in "- Private") SHALL be treated like excluded apps: no clicks, text, keys, moves, scrolls, clipboard events, frames, titles, or URLs.

#### Scenario: Incognito window
- **WHEN** the user types in a Chrome window titled "New Tab - Google Chrome (Incognito)"
- **THEN** no `text` event and no frame is recorded

### Requirement: Password field detection
An element SHALL be treated as a password field when its role is `AXSecureTextField` or `PasswordBox` or contains "Password", or when its name, case-insensitively, contains any of: password, passwd, passwort, contraseña, mot de passe, pin, secret, credential, passphrase, master key, api key, access token (screenpipe's list).

#### Scenario: Secure text field by role
- **WHEN** the clicked element's role is `AXSecureTextField`
- **THEN** it is treated as a password field

#### Scenario: Field named for an API key
- **WHEN** the clicked element is a text field named "API Key"
- **THEN** it is treated as a password field

### Requirement: Password fields
A clicked or focused password field SHALL be recorded with its role and bounds, `element_name` "[password field]", and no value, description, or ancestors. Password field contents SHALL never appear in frame text.

#### Scenario: Clicking a login password box
- **WHEN** the user clicks a password input on a login page
- **THEN** the `click` row has `element_name` "[password field]" and null `element_value`

#### Scenario: Focusing a password field
- **WHEN** the user switches to a window whose focused element is a password field
- **THEN** the `window_focus` row has `element_name` "[password field]" and null `element_value`, `element_description` and `element_ancestors`

#### Scenario: Frame of a login form
- **WHEN** a frame is captured of a form with a filled password field
- **THEN** the password field's contents are not in `accessibility_text`

### Requirement: PII redaction
Before storage, the system SHALL redact personal data and secrets from typed text, clipboard content, element values, and ancestor names using screenpipe's PII pattern list, replacing each match with its bracketed tag (such as `[EMAIL]`), and for a password keyword followed by a value keeping the keyword and replacing the value with `[PASSWORD]`.

#### Scenario: Typing an email address
- **WHEN** the user types "mail me at jane@example.com"
- **THEN** the `text` row's `text_content` is "mail me at [EMAIL]"

#### Scenario: Copying an API key
- **WHEN** the user copies a GitHub token starting with "ghp_"
- **THEN** the `clipboard` row's `text_content` contains "[GITHUB_TOKEN]" and not the token

#### Scenario: Pattern coverage
- **WHEN** captured text contains a credit card number, SSN, phone number, IP address, JWT, private key header, database connection string, URL with credentials, or a known service's API key or token
- **THEN** each is replaced by its tag before the row is written

### Requirement: Clipboard content toggle
Clipboard recording and clipboard-content recording SHALL be on by default and separately switchable off. When clipboard-content recording is off, `clipboard` events SHALL be recorded without `text_content`.

#### Scenario: Content off
- **WHEN** clipboard-content recording is off and the user copies text
- **THEN** a `clipboard` row is written with null `text_content`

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
