/// Screenpipe's two ways of matching an app name against a list, in one place. Entries are
/// lowercase; the name is lowercased before matching.
///
/// Apps are identified by their display name (`NSRunningApplication.localizedName`), as
/// screenpipe's tree walker does; see `AppIdentity`.
public enum AppNameMatch {
    /// The name contains an entry: excluded apps (`should_capture_app`), browsers
    /// (`is_known_browser`) and the walk-only exclusions (`is_excluded_app`). Broad by design,
    /// since entries are brand or process fragments.
    public static func containsAny(_ appName: String, of entries: [String]) -> Bool {
        let lower = appName.lowercased()
        return entries.contains { lower.contains($0) }
    }

    /// The name is an entry, or an entry followed by a space ("Cursor Nightly", "Microsoft Edge
    /// Helper"), so "Xcode" doesn't match "code": VS Code-like apps (`is_vscode_like`) and browser
    /// aliases (`macos_automation_target_for_app`).
    public static func isNamed(_ appName: String, anyOf entries: [String]) -> Bool {
        let lower = appName.lowercased()
        return entries.contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }
}
