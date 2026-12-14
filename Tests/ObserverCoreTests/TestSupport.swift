import Foundation
import GRDB
@testable import ObserverCore

let testSession = UUID()

func stamp(_ relativeMs: Int64) -> EventStamp {
    EventStamp(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(relativeMs) / 1000),
        sessionID: testSession,
        relativeMs: relativeMs
    )
}

func context(_ app: String = "Notes", window: String? = "Doc") -> EventContext {
    EventContext(appName: app, windowTitle: window)
}

/// An owned BGRA test image, lent to the comparer as a `BGRAFrame`.
struct TestImage {
    let width: Int
    let height: Int
    var bytes: [UInt8]

    init(_ width: Int, _ height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                let offset = (y * width + x) * 4
                bytes[offset] = b
                bytes[offset + 1] = g
                bytes[offset + 2] = r
                bytes[offset + 3] = 255
            }
        }
    }

    static func solid(_ width: Int, _ height: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> TestImage {
        TestImage(width, height) { _, _ in (r, g, b) }
    }

    static func gradient(_ width: Int, _ height: Int) -> TestImage {
        TestImage(width, height) { x, y in
            (UInt8(Float(x) / Float(width) * 255), UInt8(Float(y) / Float(height) * 255), 128)
        }
    }

    /// Dark "characters" on every other 20 px line.
    static func textPattern(_ width: Int, _ height: Int, seed: Int) -> TestImage {
        TestImage(width, height) { x, y in
            let isTextLine = (y / 20) % 2 == 0
            let isChar = ((x + seed) / 10) % 3 != 0
            return isTextLine && isChar ? (30, 30, 30) : (255, 255, 255)
        }
    }

    func withFrame<T>(_ body: (BGRAFrame) -> T) -> T {
        bytes.withUnsafeBytes { body(BGRAFrame(width: width, height: height, bytesPerRow: width * 4, bytes: $0)) }
    }
}

extension FrameComparer {
    mutating func compare(_ image: TestImage) -> Double {
        image.withFrame { compare($0) }
    }
}

extension VisualChangeProbe {
    mutating func check(_ image: TestImage, now: ContinuousClock.Instant) -> Bool {
        image.withFrame { check($0, now: now) }
    }

    mutating func seed(_ image: TestImage) {
        image.withFrame { seed($0) }
    }
}

// MARK: Storage

/// A fresh directory under the system temp folder, removed when the value is released.
final class TempDirectory: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("ObserverCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    var databasePath: String { url.appendingPathComponent(AppDatabase.fileName).path }
    var snapshots: SnapshotStore { SnapshotStore(in: url) }
}

extension AppDatabase {
    /// The first column of the first row as an integer (a count, a pragma value).
    func int(_ sql: String) throws -> Int {
        try read { try Int.fetchOne($0, sql: sql) ?? 0 }
    }

    func row(_ sql: String, _ arguments: StatementArguments = []) throws -> Row? {
        try pool.read { try Row.fetchOne($0, sql: sql, arguments: arguments) }
    }

    func execute(_ sql: String) throws {
        try pool.write { try $0.execute(sql: sql) }
    }
}

/// A typed-text event in `app` / `window`.
func textEvent(_ text: String = "hi", app: String = "Notes", window: String? = "Doc", at relativeMs: Int64 = 0) -> UIEvent {
    UIEvent(stamp: stamp(relativeMs), context: context(app, window: window), kind: .text(text))
}

/// A flush timer the test fires by hand: `sleep` suspends until `fire()`.
final class ManualTimer: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var sleep: EventWriter.Sleep {
        { _ in await self.wait() }
    }

    private func wait() async {
        await withCheckedContinuation { continuation in
            lock.withLock { waiters.append(continuation) }
        }
    }

    var armed: Bool { lock.withLock { !waiters.isEmpty } }

    func fire() {
        let fired = lock.withLock {
            defer { waiters.removeAll() }
            return waiters
        }
        fired.forEach { $0.resume() }
    }
}

/// Polls `condition` until it holds or `timeout` passes; returns whether it held.
func eventually(timeout: Duration = .seconds(2), _ condition: () async throws -> Bool) async rethrows -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return try await condition()
}

/// A clock the test advances by hand. A sleep suspends until `advance(by:)` reaches its deadline;
/// a cancelled sleep is dropped and throws, so a cancelled timer leaves no deadline behind.
final class ManualClock: Clock, @unchecked Sendable {
    typealias Instant = ContinuousClock.Instant

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var current: Instant
    private var sleepers: [Sleeper] = []

    init(now: Instant = .now) {
        current = now
    }

    var now: Instant { lock.withLock { current } }
    var minimumResolution: Swift.Duration { .zero }

    /// The deadlines of the sleeps waiting now.
    var deadlines: [Instant] { lock.withLock { sleepers.map(\.deadline) } }

    /// Whether a sleep of `duration` from now is waiting.
    func hasSleeper(for duration: Swift.Duration) -> Bool {
        lock.withLock { sleepers.contains { $0.deadline == current + duration } }
    }

    func sleep(until deadline: Instant, tolerance: Swift.Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let result: Result<Void, any Error>? = lock.withLock {
                    if Task.isCancelled { return .failure(CancellationError()) }
                    if deadline <= current { return .success(()) }
                    sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return nil
                }
                if let result { continuation.resume(with: result) }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> Sleeper? in
                guard let index = sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return sleepers.remove(at: index)
            }
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Moves the time forward and wakes every sleep whose deadline it reached.
    func advance(by duration: Swift.Duration) {
        let due = lock.withLock { () -> [Sleeper] in
            current = current + duration
            let due = sleepers.filter { $0.deadline <= current }
            sleepers.removeAll { $0.deadline <= current }
            return due
        }
        due.forEach { $0.continuation.resume() }
    }
}
