import Foundation
import ObserverCore

/// The persisted settings, in `UserDefaults`. All but "Record typed text" and pause are changed
/// with `defaults write` and read when the pipeline is created.
package struct ObserverSettings: Sendable {
    package enum Key {
        static let recordTypedText = "recordTypedText"
        static let userPaused = "userPaused"
        package static let captureKeystrokes = "captureKeystrokes"
        package static let captureMouseMove = "captureMouseMove"
        package static let captureClipboard = "captureClipboard"
        package static let captureClipboardContent = "captureClipboardContent"
        static let excludedApps = "excludedApps"
    }

    package var recorder: RecorderSettings
    package var userPaused: Bool
    var excludedApps: [String]

    package static func load(from defaults: UserDefaults = .standard) -> ObserverSettings {
        let standard = RecorderSettings()
        defaults.register(defaults: [
            Key.recordTypedText: standard.recordTypedText,
            Key.userPaused: false,
            Key.captureKeystrokes: standard.captureKeystrokes,
            Key.captureMouseMove: standard.captureMouseMove,
            Key.captureClipboard: standard.captureClipboard,
            Key.captureClipboardContent: standard.captureClipboardContent,
            Key.excludedApps: PrivacyPolicy.defaultExcludedApps,
        ])
        return ObserverSettings(
            recorder: RecorderSettings(
                recordTypedText: defaults.bool(forKey: Key.recordTypedText),
                captureKeystrokes: defaults.bool(forKey: Key.captureKeystrokes),
                captureMouseMove: defaults.bool(forKey: Key.captureMouseMove),
                captureClipboard: defaults.bool(forKey: Key.captureClipboard),
                captureClipboardContent: defaults.bool(forKey: Key.captureClipboardContent)),
            userPaused: defaults.bool(forKey: Key.userPaused),
            excludedApps: defaults.stringArray(forKey: Key.excludedApps) ?? PrivacyPolicy.defaultExcludedApps)
    }

    /// Writes the settings that change at runtime: pause and "Record typed text".
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(userPaused, forKey: Key.userPaused)
        defaults.set(recorder.recordTypedText, forKey: Key.recordTypedText)
    }
}
