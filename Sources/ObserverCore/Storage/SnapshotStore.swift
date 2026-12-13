import Foundation

/// Screenshot files: `<root>/YYYY-MM-DD/<epoch_ms>_m<displayID>.jpg`.
///
/// The folder is the UTC day of the capture time, so a retention pass can compare folder names
/// against a UTC cutoff.
package struct SnapshotStore: Sendable {
    package let root: URL

    package init(root: URL) {
        self.root = root
    }

    /// The `snapshots` folder of a data directory (by default `AppDatabase.defaultDirectory`).
    package init(in directory: URL = AppDatabase.defaultDirectory) {
        self.init(root: directory.appendingPathComponent("snapshots", isDirectory: true))
    }

    package func url(timestamp: Date, displayID: UInt32) -> URL {
        root
            .appendingPathComponent(DBTimestamp.utcDay(timestamp), isDirectory: true)
            .appendingPathComponent("\(DBTimestamp.epochMilliseconds(timestamp))_m\(displayID).jpg")
    }

    /// Writes the JPEG, creating its day folder, and returns its location.
    package func write(jpeg: Data, timestamp: Date, displayID: UInt32) throws -> URL {
        let url = url(timestamp: timestamp, displayID: displayID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: url, options: .atomic)
        return url
    }

    /// Deletes a snapshot whose frame was not stored. A missing file is not an error.
    package func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
