import Foundation

/// The persisted settings, in the host app's `UserDefaults`: pause and the five recording options,
/// written on every change, and `excludedApps`, read when the observer is created and changed only
/// with `defaults write`. A missing key reads as its default; nothing is registered in the host's
/// defaults.
package struct ObserverSettings: Sendable, Equatable {
    package enum Key {
        static let userPaused = "userPaused"
        static let recordTypedText = "recordTypedText"
        static let captureKeystrokes = "captureKeystrokes"
        static let captureMouseMove = "captureMouseMove"
        static let captureClipboard = "captureClipboard"
        static let captureClipboardContent = "captureClipboardContent"
        package static let excludedApps = "excludedApps"
    }

    package var recorder: RecorderSettings
    package var userPaused: Bool
    package var excludedApps: [String]

    package init(
        recorder: RecorderSettings = RecorderSettings(), userPaused: Bool = false,
        excludedApps: [String] = PrivacyPolicy.defaultExcludedApps
    ) {
        self.recorder = recorder
        self.userPaused = userPaused
        self.excludedApps = excludedApps
    }

    package static func load(from defaults: UserDefaults) -> ObserverSettings {
        let standard = ObserverSettings()
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) as? Bool ?? fallback
        }
        return ObserverSettings(
            recorder: RecorderSettings(
                recordTypedText: bool(Key.recordTypedText, standard.recorder.recordTypedText),
                captureKeystrokes: bool(Key.captureKeystrokes, standard.recorder.captureKeystrokes),
                captureMouseMove: bool(Key.captureMouseMove, standard.recorder.captureMouseMove),
                captureClipboard: bool(Key.captureClipboard, standard.recorder.captureClipboard),
                captureClipboardContent: bool(Key.captureClipboardContent, standard.recorder.captureClipboardContent)),
            userPaused: bool(Key.userPaused, standard.userPaused),
            excludedApps: defaults.stringArray(forKey: Key.excludedApps) ?? standard.excludedApps)
    }

    /// Writes pause and the recording options. `excludedApps` is never written.
    package func save(to defaults: UserDefaults) {
        defaults.set(userPaused, forKey: Key.userPaused)
        defaults.set(recorder.recordTypedText, forKey: Key.recordTypedText)
        defaults.set(recorder.captureKeystrokes, forKey: Key.captureKeystrokes)
        defaults.set(recorder.captureMouseMove, forKey: Key.captureMouseMove)
        defaults.set(recorder.captureClipboard, forKey: Key.captureClipboard)
        defaults.set(recorder.captureClipboardContent, forKey: Key.captureClipboardContent)
    }
}
