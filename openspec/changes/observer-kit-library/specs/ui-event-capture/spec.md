# Spec Delta

## MODIFIED Requirements

### Requirement: Unattributable clicks are dropped
A click SHALL be dropped when it is in the top 30 points of the screen (menu bar), the app name is unknown, the element can't be resolved within 2 s, the element's process differs from the click's target, it targets the host app process that runs ObserverKit, or the window's title (`AXTitle`, else `AXDescription`) is missing or blank.

#### Scenario: Clicking the observer's own menu
- **WHEN** the user clicks the host app's menu bar item or a button in its window
- **THEN** no `click` row is written

#### Scenario: Clicking a menu bar menu
- **WHEN** the user clicks a menu in the menu bar, which belongs to no window
- **THEN** no `click` row is written
