# Spec Delta

## MODIFIED Requirements

### Requirement: Observer excludes itself
The system SHALL never record `click` events targeting the host app process that runs ObserverKit, and SHALL never capture the host app's UI into frames.

#### Scenario: Opening the observer menu
- **WHEN** the user clicks the host app's menu bar item or a button in its window
- **THEN** no `click` event names the host app

#### Scenario: Host app window on screen
- **WHEN** a frame is captured while a host app window is visible on that display
- **THEN** the screenshot does not show the host app's window
