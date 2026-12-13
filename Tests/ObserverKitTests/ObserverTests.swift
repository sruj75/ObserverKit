import Foundation
import ObserverKit
import Testing

/// The control door, seen from a host app. Every test uses a throwaway data directory and a fresh
/// defaults suite, removed in a `defer` after the observer shut down, and none calls `start()`: in
/// a process with Accessibility it would record the developer.
@MainActor
@Suite struct ObserverTests {
    /// A temporary data directory and defaults suite. Call `remove()` once the observers are shut
    /// down.
    final class Sandbox {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObserverKitTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "ObserverKitTests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() {
            defaults = UserDefaults(suiteName: suiteName)!
        }

        func remove() {
            defaults.removePersistentDomain(forName: suiteName)
            // Removing the domain leaves an empty plist behind.
            try? FileManager.default.removeItem(at: URL.libraryDirectory
                .appendingPathComponent("Preferences/\(suiteName).plist"))
            try? FileManager.default.removeItem(at: directory)
        }

        @MainActor
        func observer() throws -> Observer {
            try Observer(dataDirectory: directory, defaults: defaults)
        }
    }

    @Test func creatingWithoutStartingSucceeds() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        // Which permissions are granted depends on the process running the tests; the status
        // reports one state for each.
        for permission in Permission.allCases {
            _ = observer.status[permission]
        }
        #expect(FileManager.default.fileExists(atPath: sandbox.directory.appendingPathComponent("db.sqlite").path))
        await observer.shutdown()
    }

    @Test func unwritableDataDirectoryThrows() throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true)
        // A regular file where a folder is needed: the directory can't be created.
        let file = sandbox.directory.appendingPathComponent("not-a-folder")
        try Data().write(to: file)
        #expect(throws: (any Error).self) {
            try Observer(dataDirectory: file.appendingPathComponent("data"), defaults: sandbox.defaults)
        }
    }

    @Test func shuttingDownTwiceReturnsAtOnce() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        await observer.shutdown()
        let start = ContinuousClock.now
        await observer.shutdown()
        #expect(ContinuousClock.now - start < .milliseconds(100))
    }

    // MARK: Pause and options

    @Test func optionDefaults() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        let options = observer.status.options
        #expect(options == RecordingOptions())
        #expect(options.typedText && !options.keystrokes && !options.mouseMoves)
        #expect(options.clipboard && options.clipboardContent)
        #expect(!observer.status.isPaused)
        await observer.shutdown()
    }

    @Test func pauseAndOptionsSurviveANewObserver() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let options = RecordingOptions(
            typedText: false, keystrokes: true, mouseMoves: true, clipboard: false, clipboardContent: false)
        let first = try sandbox.observer()
        await first.setPaused(true)
        await first.setRecordingOptions(options)
        await first.shutdown()

        let second = try sandbox.observer()
        #expect(second.status.isPaused)
        #expect(second.status.options == options)
        await second.shutdown()
    }

    @Test func eachChangeIsAnnouncedOnce() async throws {
        let sandbox = Sandbox()
        defer { sandbox.remove() }
        let observer = try sandbox.observer()
        var announced: [ObserverStatus] = []
        observer.onStatusChange = { announced.append($0) }

        await observer.setPaused(true)
        #expect(announced.count == 1)
        #expect(announced.last?.isPaused == true)

        var options = observer.status.options
        options.mouseMoves = true
        await observer.setRecordingOptions(options)
        #expect(announced.count == 2)
        #expect(announced.last?.options.mouseMoves == true)
        #expect(announced.last == observer.status)

        // Setting what is already set changes nothing, so nothing is announced.
        await observer.setPaused(true)
        await observer.setRecordingOptions(options)
        #expect(announced.count == 2)
        await observer.shutdown()
    }

    // MARK: Data directory

    @Test func dataDirectoryIsKnownBeforeAnyObserver() {
        let directory = Observer.dataDirectory
        #expect(directory.lastPathComponent == "NeuroprodObserver")
        #expect(directory.deletingLastPathComponent() == URL.applicationSupportDirectory)
    }
}
