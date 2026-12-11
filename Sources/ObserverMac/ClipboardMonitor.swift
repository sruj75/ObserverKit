import AppKit
import ObserverCore
import os

/// A pasteboard change to record as a `clipboard` event.
public struct ClipboardCapture: Sendable, Equatable {
    public var operation: ClipboardOperation
    /// The pasteboard's plain text; nil when content recording is off, the main thread didn't
    /// answer, or there is no text.
    public var text: String?
    /// The focus the copy happened in, for the event's app and window.
    public var focus: FocusSnapshot
    public var timestamp: Date
}

/// Reads the pasteboard for clipboard events, as screenpipe's clipboard worker and poller
/// (`platform/macos.rs`, `clipboard_delivery.rs`, `input_focus.rs`).
///
/// - `request(_:)` handles Cmd+C/X/V: it waits the operation's delay (50 ms for copy and cut). At
///   most 4 requests wait; more are dropped, as screenpipe's bounded worker queue does.
/// - A 750 ms `changeCount` poll, seeded at `start()`, reports changes made any other way as `p`.
///   It runs without Input Monitoring. Its watermark advances only when a read saw the pasteboard
///   (or the focus refused it), so an unstable read is retried on the next tick.
/// - Each read: the focus must pass `allowsFocusEvents` before the read, and the focus snapshot
///   must be unchanged after it (`with_allowed_focus`); then a stable read (the change count equal
///   before and after, up to 3 tries); then `ClipboardGate`, so a change is delivered once and the
///   watermark advances only on delivery.
/// - Requests and poll ticks run one at a time on one serial queue, so a read and its admission
///   can't be overtaken by a newer read (screenpipe holds its delivery lock across both).
/// - `changeCount` is read on that queue. Only the string read hops to the main thread, which
///   AppKit requires for it. If the main thread doesn't answer within 2 s, the event is still
///   recorded without text and content reading is off for the session, as screenpipe's
///   `get_clipboard` does (`CLIPBOARD_MAIN_QUEUE_TIMEOUT`).
///
/// Guarantee: `captures` holds only changes made while the focus passed `allowsFocusEvents` and
/// stayed the same through the read, each change once. Consumers need not check the focus again.
public final class ClipboardMonitor: @unchecked Sendable {
    /// Screenpipe's `CLIPBOARD_POLL_INTERVAL_MS`.
    public static let pollInterval: Duration = .milliseconds(750)
    public static let readTimeout: DispatchTimeInterval = .seconds(2)
    /// Screenpipe's worker queue bound.
    public static let maxWaitingRequests = 4

    public let captures: AsyncStream<ClipboardCapture>
    private let continuation: AsyncStream<ClipboardCapture>.Continuation
    private let policy: PrivacyPolicy
    private let focus: @Sendable () -> FocusSnapshot
    private let readContent: Bool
    private let queue = DispatchQueue(label: "com.neuroprod.observer.clipboard", qos: .utility)
    private let state: OSAllocatedUnfairLock<State>

    /// Read and written only on `queue`.
    private var gate: ClipboardGate
    private var watermark: ClipboardPollWatermark

    private struct State {
        var poller: Task<Void, Never>?
        var waitingRequests = 0
        var contentDisabled = false
        var stopped = false
    }

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "clipboard")

    /// `focus` returns the current `FocusTracker` snapshot. `readContent` false records events
    /// without text (`captureClipboardContent`).
    public init(policy: PrivacyPolicy, readContent: Bool, focus: @escaping @Sendable () -> FocusSnapshot) {
        self.policy = policy
        self.readContent = readContent
        self.focus = focus
        (captures, continuation) = AsyncStream.makeStream(of: ClipboardCapture.self)
        let count = NSPasteboard.general.changeCount
        gate = ClipboardGate(initialChangeCount: count)
        watermark = ClipboardPollWatermark(seed: count)
        state = OSAllocatedUnfairLock(initialState: State())
    }

    /// Starts the poll. The gate was seeded at init, so content copied before is never recorded.
    public func start() {
        let task = Task { [self] in
            await onQueue { [self] in watermark.reseed(NSPasteboard.general.changeCount) }
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pollInterval)
                guard !Task.isCancelled else { break }
                await onQueue { [self] in poll() }
            }
        }
        state.withLock { $0.poller = task }
    }

    public func stop() {
        state.withLock {
            $0.poller?.cancel()
            $0.stopped = true
        }
        continuation.finish()
    }

    /// Handles a Cmd+C, Cmd+X or Cmd+V key-down.
    public func request(_ operation: ClipboardOperation) {
        let accepted = state.withLock { state -> Bool in
            guard !state.stopped, state.waitingRequests < Self.maxWaitingRequests else { return false }
            state.waitingRequests += 1
            return true
        }
        guard accepted else {
            Self.logger.debug("clipboard request queue full; dropping \(String(describing: operation), privacy: .public)")
            return
        }
        queue.async { [self] in
            Thread.sleep(forTimeInterval: operation.readDelay.timeInterval)
            state.withLock { $0.waitingRequests -= 1 }
            capture(operation)
        }
    }

    // MARK: On `queue`

    /// Screenpipe's `run_clipboard_poller` tick; `ClipboardPollWatermark` decides.
    private func poll() {
        let current = NSPasteboard.general.changeCount
        let allowed = policy.allowsFocusEvents(focus().privacyTarget)
        guard watermark.shouldRead(changeCount: current, focusAllowed: allowed) else { return }
        watermark.didRead(observed: capture(.polled))
    }

    /// Reads, checks and delivers one capture. Returns the change count the read saw, nil when
    /// nothing was read.
    @discardableResult
    private func capture(_ operation: ClipboardOperation) -> Int? {
        guard !state.withLock({ $0.stopped }) else { return nil }
        let before = focus()
        guard policy.allowsFocusEvents(before.privacyTarget) else { return nil }
        let wantsText = readContent
        let pasteboard = NSPasteboard.general
        guard let read = StableRead.read(
            changeCount: { pasteboard.changeCount },
            content: { wantsText ? readStringOnMain() : nil })
        else { return nil }
        guard focus().generation == before.generation else { return read.changeCount }
        // Pastes are always delivered: pasting twice is two actions.
        guard gate.admit(changeCount: operation == .paste ? nil : read.changeCount) else {
            return read.changeCount
        }
        let text = read.content.flatMap { $0.isEmpty ? nil : $0 }
        continuation.yield(ClipboardCapture(operation: operation, text: text, focus: before, timestamp: Date()))
        return read.changeCount
    }

    /// The pasteboard string, read on the main thread within `readTimeout`. A read still blocked
    /// there when the timeout fires is abandoned, and content reading is off for the session.
    private func readStringOnMain() -> String? {
        // A timeout during an earlier try of this stable read must not cost another 2 s.
        guard !state.withLock({ $0.contentDisabled }) else { return nil }
        let box = OSAllocatedUnfairLock<String?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            let text = NSPasteboard.general.string(forType: .string)
            box.withLock { $0 = text }
            done.signal()
        }
        guard done.wait(timeout: .now() + Self.readTimeout) == .success else {
            Self.logger.error("pasteboard read timed out on the main thread; clipboard content disabled for this session")
            state.withLock { $0.contentDisabled = true }
            return nil
        }
        return box.withLock { $0 }
    }

    private func onQueue(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                work()
                continuation.resume()
            }
        }
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
