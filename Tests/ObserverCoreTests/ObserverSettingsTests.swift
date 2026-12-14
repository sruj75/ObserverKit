import Foundation
import Testing
@testable import ObserverCore

@Suite struct ObserverSettingsTests {
    /// A fresh defaults suite, removed when the test ends.
    final class Suite {
        let name = "ObserverSettingsTests-\(UUID().uuidString)"
        let defaults: UserDefaults
        init() { defaults = UserDefaults(suiteName: name)! }
        deinit {
            defaults.removePersistentDomain(forName: name)
            // Removing the domain leaves an empty plist behind.
            try? FileManager.default.removeItem(at: URL.libraryDirectory.appendingPathComponent("Preferences/\(name).plist"))
        }
    }

    @Test func emptyDefaultsLoadTheDefaults() {
        let suite = Suite()
        #expect(ObserverSettings.load(from: suite.defaults) == ObserverSettings())
    }

    @Test func saveThenLoadRoundTrips() {
        let suite = Suite()
        let settings = ObserverSettings(
            recorder: RecorderSettings(
                recordTypedText: false, captureKeystrokes: true, captureMouseMove: true,
                captureClipboard: false, captureClipboardContent: false),
            userPaused: true)
        settings.save(to: suite.defaults)
        #expect(ObserverSettings.load(from: suite.defaults) == settings)
    }

    @Test func excludedAppsReplaceTheBuiltInList() {
        let suite = Suite()
        suite.defaults.set(["Slack"], forKey: ObserverSettings.Key.excludedApps)
        let settings = ObserverSettings.load(from: suite.defaults)
        #expect(settings.excludedApps == ["Slack"])

        let policy = PrivacyPolicy(excludedApps: settings.excludedApps)
        #expect(!policy.shouldCaptureApp("Slack"))
        #expect(policy.shouldCaptureApp("1Password"))
    }

    @Test func savingNeverWritesExcludedApps() {
        let suite = Suite()
        ObserverSettings(excludedApps: ["Slack"]).save(to: suite.defaults)
        #expect(suite.defaults.object(forKey: ObserverSettings.Key.excludedApps) == nil)
    }
}
