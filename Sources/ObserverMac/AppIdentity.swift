import AppKit

/// App names, from `NSRunningApplication.localizedName`.
///
/// Screenpipe's recorder uses libproc's `proc_name` because a null `NSString` crashed its Rust
/// bindings during focus transitions; Swift's optional has no such crash. One name source keeps
/// event and frame app names equal, which `EventWriter`'s frame-link guard compares.
public enum AppIdentity {
    /// The app's display name, or nil when the pid has no running app or no name.
    public static func name(pid: pid_t) -> String? {
        guard pid > 0, let name = NSRunningApplication(processIdentifier: pid)?.localizedName,
              !name.isEmpty
        else { return nil }
        return name
    }

    /// The executable's name ("Cursor"), which is what screenpipe's `proc_name` returns. App-family
    /// rules keyed on screenpipe's lowercase names check it too, because a display name can be
    /// rebranded: Cursor's `localizedName` is "Grok Build".
    public static func processName(pid: pid_t) -> String? {
        guard pid > 0, let name = NSRunningApplication(processIdentifier: pid)?.executableURL?.lastPathComponent,
              !name.isEmpty
        else { return nil }
        return name
    }
}
