/// Two ways of matching an app name against a list of lowercase entries. Names come from
/// `AppIdentity`.
package enum AppNameMatch {
    /// The name contains an entry. Used for excluded apps, browsers and walk-only exclusions;
    /// broad by design, since entries are brand or process fragments.
    package static func containsAny(_ appName: String, of entries: [String]) -> Bool {
        let lower = appName.lowercased()
        return entries.contains { lower.contains($0) }
    }

    /// The name is an entry, or an entry followed by a space ("Cursor Nightly", "Microsoft Edge
    /// Helper"), so "Xcode" doesn't match "code". Used for VS Code-like apps and browser aliases.
    package static func isNamed(_ appName: String, anyOf entries: [String]) -> Bool {
        let lower = appName.lowercased()
        return entries.contains { lower == $0 || lower.hasPrefix($0 + " ") }
    }
}
