import AppKit
import Darwin

/// App names, from two sources.
///
/// - The recorder (focus events, the input focus, clicks) names an app by its process name, read
///   with libproc's `proc_name`. It is stable and not localized, so "Keychain Access" matches the
///   excluded list on any system language.
/// - Frames (the window walk) and the screenshot exclusion use the localized display name, which
///   is also what the window list reports (`kCGWindowOwnerName`).
///
/// The two agree for most apps (Safari, Mail, Notes, Google Chrome); `EventWriter`'s frame-link
/// guard compares them.
package enum AppIdentity {
    /// The app's display name, or nil when the pid has no running app or no name.
    package static func name(pid: pid_t) -> String? {
        guard pid > 0, let name = NSRunningApplication(processIdentifier: pid)?.localizedName,
              !name.isEmpty
        else { return nil }
        return name
    }

    /// The process name from `proc_name` ("Cursor", "Keychain Access"), trimmed; nil when the
    /// pid is gone or has none.
    package static func processName(pid: pid_t) -> String? {
        guard pid > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: 1024)
        let written = proc_name(pid, &buffer, UInt32(buffer.count))
        guard written > 0 else { return nil }
        let bytes = buffer.prefix(Int(written)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The recorder's name for the focused app: the process name, else "pid-<pid>".
    package static func recorderName(pid: pid_t) -> String {
        processName(pid: pid) ?? "pid-\(pid)"
    }
}
