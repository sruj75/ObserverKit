# Spec Delta

## REMOVED Requirements

### Requirement: Menu bar only
**Reason**: The menu bar app is deleted. ObserverKit is a library with no UI; the host app decides how to present itself.
**Migration**: None in this repo. The host app shows recording state from `recording-control` "Status".

### Requirement: Recording starts automatically
**Reason**: There is no app to launch. Starting is the host app's call.
**Migration**: `recording-control` "Recording starts on start": start honours the persisted pause.

### Requirement: Permission status
**Reason**: There is no menu to show it.
**Migration**: `recording-control` "Status", "Status changes are announced" and "Requesting a permission".

### Requirement: Browser private-window check permission
**Reason**: There is no menu row. The check becomes one more permission.
**Migration**: `recording-control` "Browser private-window check permission".

### Requirement: Partial-permission operation
**Reason**: The behavior belongs to the library, not to an app.
**Migration**: `recording-control` "Partial-permission operation", unchanged in substance.

### Requirement: User controls
**Reason**: There is no menu. "Open Data Folder" and Quit are host app features.
**Migration**: `recording-control` "Pausing", "Recording options", "Data directory" and "Clean shutdown".

### Requirement: Capture settings
**Reason**: All five recording options are now set through the control door, not only "Record typed text", and they live in the host app's user defaults.
**Migration**: `recording-control` "Recording options" and "Settings storage". Values written under `com.neuroprod.observer` are not carried over.

### Requirement: Recording summary
**Reason**: Only the menu used today's counts.
**Migration**: The host app counts rows in `activity_frames` and `activity_events` (see `activity-views`).

### Requirement: Clean shutdown
**Reason**: Shutdown is now a library call made by the host app.
**Migration**: `recording-control` "Clean shutdown".
