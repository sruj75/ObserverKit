import Foundation

/// Screenshot files: `<root>/YYYY-MM-DD/<epoch_ms>_m<displayID>.jpg`.
///
/// The folder is the UTC day of the capture time, as screenpipe's `snapshot_writer` names it, so
/// a retention pass can compare folder names against a UTC cutoff.
public struct SnapshotStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The `snapshots` folder of a data directory (by default `AppDatabase.defaultDirectory`).
    public init(in directory: URL = AppDatabase.defaultDirectory) {
        self.init(root: directory.appendingPathComponent("snapshots", isDirectory: true))
    }

    public func url(timestamp: Date, displayID: UInt32) -> URL {
        root
            .appendingPathComponent(DBTimestamp.utcDay(timestamp), isDirectory: true)
            .appendingPathComponent("\(DBTimestamp.epochMilliseconds(timestamp))_m\(displayID).jpg")
    }

    /// Writes the JPEG, creating its day folder, and returns its location.
    public func write(jpeg: Data, timestamp: Date, displayID: UInt32) throws -> URL {
        let url = url(timestamp: timestamp, displayID: displayID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpeg.write(to: url, options: .atomic)
        return url
    }

    /// Deletes a snapshot whose frame was not stored. A missing file is not an error.
    public func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}
