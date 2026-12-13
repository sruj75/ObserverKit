import Foundation
import ObserverKit
import Testing

/// The control door, seen from a host app. Every test uses a throwaway data directory and a fresh
/// defaults suite, and none calls `start()`: in a process with Accessibility it would record the
/// developer.
@MainActor
@Suite struct ObserverTests {
    /// A temporary data directory and defaults suite, removed when the test ends.
    final class Sandbox {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ObserverKitTests-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "ObserverKitTests-\(UUID().uuidString)"
        let defaults: UserDefaults

        init() {
            defaults = UserDefaults(suiteName: suiteName)!
        }

        deinit {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }

        @MainActor
        func observer() throws -> Observer {
            try Observer(dataDirectory: directory, defaults: defaults)
        }
    }

    @Test func creatingWithoutStartingSucceeds() async throws {
        let sandbox = Sandbox()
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
        try FileManager.default.createDirectory(at: sandbox.directory, withIntermediateDirectories: true)
        // A regular file where a folder is needed: the directory can't be created.
        let file = sandbox.directory.appendingPathComponent("not-a-folder")
        try Data().write(to: file)
        #expect(throws: (any Error).self) {
            try Observer(dataDirectory: file.appendingPathComponent("data"), defaults: sandbox.defaults)
        }
    }

    @Test func shuttingDownTwiceReturnsAtOnce() async throws {
        let observer = try Sandbox().observer()
        await observer.shutdown()
        let start = ContinuousClock.now
        await observer.shutdown()
        #expect(ContinuousClock.now - start < .milliseconds(100))
    }

    @Test func dataDirectoryIsKnownBeforeAnyObserver() {
        let directory = Observer.dataDirectory
        #expect(directory.lastPathComponent == "NeuroprodObserver")
        #expect(directory.deletingLastPathComponent() == URL.applicationSupportDirectory)
    }
}
