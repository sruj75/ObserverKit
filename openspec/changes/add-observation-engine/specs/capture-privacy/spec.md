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
The system SHALL maintain a list of excluded apps, matched case-insensitively by substring of the app name, defaulting to: 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Passwords. While an excluded app is focused, the system SHALL record no `text`, `key`, `move`, `scroll`, `clipboard` or `window_focus` events and no frames, and SHALL record no `click` events targeting an excluded app's windows.

Screenpipe parity: same as screenpipe's focus gate (`should_capture_target`).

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
Switching to an excluded app or a private browsing window SHALL record an `app_switch` event with the app name only, and SHALL NOT record a frame, window title, URL, or focused-element context. Time spent in the app SHALL be derivable from that row and the next `app_switch` row.

Screenpipe parity: deliberate difference. Screenpipe writes no `app_switch` for excluded apps, which hides time spent in them; we keep the name so "10 minutes in 1Password" is visible.

#### Scenario: Switching into an excluded app
- **WHEN** the user switches to Keychain Access
- **THEN** an `app_switch` row is written with `text_content` "Keychain Access", null `window_title`, null element columns, and no frame

#### Scenario: Time spent in a password manager
- **WHEN** the user switches to 1Password, stays 10 minutes, and switches to Safari
- **THEN** the `app_switch` rows for 1Password and Safari are 10 minutes apart and no other rows are written for that period

### Requirement: Private browsing windows
For a private browsing window the system SHALL record no `click` or `window_focus` events and no frames, and `app_switch` follows "Excluded app switch". `text`, `key`, `move`, `scroll` and `clipboard` events SHALL be recorded as in any other window, still subject to password fields, Secure Input and PII redaction.

Screenpipe parity: same scope as screenpipe; its focus gate (`input_focus.rs`) does not block input in private windows.

#### Scenario: Clicking in an incognito window
- **WHEN** the user clicks a link in a Chrome window titled "New Tab - Google Chrome (Incognito)"
- **THEN** no `click` event and no frame is recorded

#### Scenario: Typing in an incognito window
- **WHEN** the user types "hello" in an incognito window
- **THEN** a `text` row "hello" is written and no frame is recorded

### Requirement: Private browsing detection
A window SHALL be private when its `AXIdentifier` contains "incognito" or "private" (case-insensitive), when a Chrome-based browser (Chrome, Edge, Brave, Vivaldi, Opera, Chromium) with granted Automation permission reports it incognito over AppleScript, or when its title contains an indicator from screenpipe's localized list.

Screenpipe parity: same three checks as screenpipe's `tree/macos.rs` and `incognito/macos.rs`.

#### Scenario: Title marker
- **WHEN** a window is titled "Neuer Tab - Google Chrome (Inkognito)"
- **THEN** it is treated as private

#### Scenario: Private window without a title marker
- **WHEN** the user clicks in an Arc or Dia private window whose title is just the page title and whose `AXIdentifier` is "bigIncognitoBrowserWindow-1"
- **THEN** no `click` event and no frame is recorded

#### Scenario: Chrome incognito asked directly
- **WHEN** Automation permission for Chrome is granted and the user clicks in an incognito window whose title has no marker
- **THEN** no `click` event and no frame is recorded

### Requirement: Browser query lifecycle
A browser answer SHALL be used only if its query started after the window got its current title; until then, `click`, `window_focus` and `app_switch` decisions and frames for that window SHALL wait for it. A query that fails or is unanswered after 2 s SHALL leave the decision to the other two checks (a window last reported private stays private) and pause queries to that browser for 30 seconds.

Screenpipe parity: 30 s backoff as in screenpipe; waiting for the answer is ours.

#### Scenario: Chrome without Automation permission
- **WHEN** Automation permission for Chrome is not granted
- **THEN** Chrome is never sent an Apple Event and only the identifier and title checks apply

#### Scenario: Browser query fails
- **WHEN** the AppleScript query to Chrome times out
- **THEN** the identifier and title checks decide, and Chrome is not queried again for 30 seconds

#### Scenario: New tab before the answer
- **WHEN** the user navigates in a normal Chrome window and clicks before Chrome has answered for the new title
- **THEN** the `window_focus` and `click` rows are written once Chrome answers "normal"

#### Scenario: Incognito tab before the answer
- **WHEN** the user opens an incognito window whose title has no marker and clicks before Chrome has answered
- **THEN** no `click` or `window_focus` row and no frame is written

### Requirement: Password-manager browser extensions
A window showing a browser extension page (an `AXWebArea` whose URL scheme is `chrome-extension`, `moz-extension`, `safari-web-extension` or `extension`) SHALL be treated like an excluded app when the page title, or the name or value of an element at most two levels inside it, contains an excluded app's name.

Screenpipe parity: screenpipe runs the same check against its user-defined ignore rules; we run it against the excluded-app list.

#### Scenario: Bitwarden popup in Chrome
- **WHEN** the user opens the Bitwarden extension popup in Chrome, whose page title is "New Login" and whose header reads "Bitwarden", and types in it
- **THEN** no `text`, `click` or frame is recorded for the popup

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

### Requirement: Typing into password fields
While the focused element is a password field, the system SHALL record no `text` or `key` events, and a paste SHALL be recorded without `text_content`.

Screenpipe parity: screenpipe skips password fields for typed text too; the paste rule is ours.

#### Scenario: Typing into a web password field without Secure Input
- **WHEN** the user types into a password field in an Electron app that does not enable Secure Input
- **THEN** no `text` row is written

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

### Requirement: Concealed clipboard content
When the pasteboard carries the `org.nspasteboard.ConcealedType` or `org.nspasteboard.TransientType` marker (set by password managers), the system SHALL record the `clipboard` event without `text_content`.

Screenpipe parity: deliberate difference. Screenpipe stores such content, which leaks a password copied in an excluded app and pasted elsewhere.

#### Scenario: Copying a password from 1Password and pasting it in Safari
- **WHEN** the user copies a password in 1Password and presses Cmd+V in a Safari login form
- **THEN** no `clipboard` row exists for the copy, and the paste row has null `text_content`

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
The system SHALL never record events targeting its own windows or menus, and SHALL never capture its own UI into frames. The observer SHALL be recognized by bundle identifier or process id, for every event type.

Screenpipe parity: stricter. Screenpipe recognizes itself by process id, for clicks only.

#### Scenario: Opening the observer menu
- **WHEN** the user opens the observer's menu bar menu
- **THEN** no `click` or `app_switch` event names Neuroprod Observer
