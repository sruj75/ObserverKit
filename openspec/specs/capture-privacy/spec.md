# capture-privacy Specification

## Purpose

Defines what the observer must never record and how pausing, screen lock, excluded apps and private windows suppress UI events and frames, so privacy holds regardless of which capture path is involved.

## Requirements

### Requirement: Local-only data
All captured data SHALL be stored only on the local machine. The system SHALL NOT send captured data, or any derivative of it, over the network.

#### Scenario: No network use
- **WHEN** the observer records for an hour
- **THEN** it opens no network connections carrying captured data

### Requirement: Excluded apps
Excluded apps SHALL be matched case-insensitively by substring of the app name, defaulting to: 1Password, Bitwarden, LastPass, Dashlane, KeePassXC, Keychain Access, Credential Manager. While an excluded or unnamed app is focused, the system SHALL record no events of any type and no frames. Clicks on an excluded app's windows SHALL NOT be recorded.

Screenpipe parity: same list and gates as screenpipe (`excluded_apps`, `input_focus.rs`, `validate_click_preflight`).

#### Scenario: Typing in a password manager
- **WHEN** the user focuses 1Password and types a master password
- **THEN** no `text` event and no frame is recorded for that period

#### Scenario: Switching into an excluded app
- **WHEN** the user switches to Keychain Access
- **THEN** no `app_switch` or `window_focus` row is written

#### Scenario: Clicking into an excluded app
- **WHEN** the user clicks a window belonging to Bitwarden
- **THEN** no `click` event is recorded for that click

#### Scenario: Copying in an excluded app
- **WHEN** the user presses Cmd+C while 1Password is focused
- **THEN** no `clipboard` event is recorded for that copy

### Requirement: Private browsing windows
For a private browsing window the system SHALL record no `click` events and no frames. `app_switch`, `window_focus`, `text`, `key`, `move`, `scroll` and `clipboard` events SHALL be recorded as in any other window, still subject to PII redaction.

Screenpipe parity: same scope as screenpipe; its focus gate (`input_focus.rs`) does not check private windows, and its click and tree-walk paths do.

#### Scenario: Clicking in an incognito window
- **WHEN** the user clicks a link in a Chrome window titled "New Tab - Google Chrome (Incognito)"
- **THEN** no `click` event and no frame is recorded

#### Scenario: Typing in an incognito window
- **WHEN** the user types "hello" in an incognito window
- **THEN** a `text` row "hello" is written and no frame is recorded

### Requirement: Private windows in screenshots
Every screenshot SHALL leave out each on-screen app window whose window-server title has a private-browsing marker, or that a Chrome-based browser with Automation permission reports incognito, even when it is not focused.

Screenpipe parity: `excluded_sck_window_ids_from_cg_windows`. Chrome's window-server title has no marker, so without Automation its unfocused incognito windows are drawn, as in screenpipe. Arc and Dia private windows are found only when focused.

#### Scenario: Incognito window left visible
- **WHEN** Automation is granted for Chrome and the user switches from an incognito window to a normal Chrome window while the incognito window stays visible
- **THEN** the `window_focus` frame's screenshot does not show the incognito window

### Requirement: Screenshot exclusion freshness
The windows to leave out of a screenshot SHALL be worked out within 5 seconds for each capture. When that does not finish, a stored frame SHALL use the last answer only if it is at most 60 seconds old, and otherwise be stored without a screenshot.

Screenpipe parity: `capture_exclusions.rs` (`EXCLUSION_REFRESH_TIMEOUT`, `EXCLUSION_STORAGE_MAX_STALENESS`).

#### Scenario: Exclusion unknown
- **WHEN** working out the windows to leave out has not finished for more than 60 seconds
- **THEN** frames are stored with a null `snapshot_path`

### Requirement: Private browsing detection
For clicks, a window SHALL be private when its title contains an indicator from screenpipe's localized list. For frames, it SHALL also be private when its `AXIdentifier` contains "incognito" or "private", or when a Chrome-based browser with Automation permission reports it incognito.

Screenpipe parity: clicks check the title only (`validate_click_window_title`); frames as `tree/macos.rs`.

#### Scenario: Title marker
- **WHEN** a window is titled "Neuer Tab - Google Chrome (Inkognito)"
- **THEN** no `click` event and no frame is recorded for it

#### Scenario: Private window without a title marker
- **WHEN** an Arc or Dia private window whose title is just the page title has the `AXIdentifier` "bigIncognitoBrowserWindow-1"
- **THEN** no frame is recorded for it, and clicks in it are recorded

#### Scenario: Chrome incognito asked directly
- **WHEN** Automation permission for Chrome is granted and an incognito window's title has no marker
- **THEN** no frame is recorded for it

### Requirement: Browser query
The system SHALL ask a Chrome-based browser (Chrome, Edge, Brave, Vivaldi, Opera, Chromium) for its incognito window titles only with Automation permission. An answer SHALL be reused for 2 seconds; after a failed query the browser SHALL not be asked for 30 seconds. A window SHALL count as reported only when its title equals a reported title.

Screenpipe parity: same as `NativeQueryCache` in `incognito/macos.rs`.

#### Scenario: Chrome without Automation permission
- **WHEN** Automation permission for Chrome is not granted
- **THEN** Chrome is never sent an Apple Event and only the identifier and title checks apply

#### Scenario: Browser query fails
- **WHEN** the AppleScript query to Chrome fails
- **THEN** the identifier and title checks decide, and Chrome is not queried again for 30 seconds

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
The system SHALL never record `click` events targeting its own process, and SHALL never capture its own UI into frames.

Screenpipe parity: clicks as screenpipe's `OwnProcess` / `OwnElement` drops.

#### Scenario: Opening the observer menu
- **WHEN** the user clicks the observer's menu bar item
- **THEN** no `click` event names Neuroprod Observer
