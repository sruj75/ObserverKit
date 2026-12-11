import Foundation
import ObserverCore
import os

/// Whether a window may be captured into a frame: `PrivacyPolicy.allowsFrame` with the browser's
/// incognito answer filled in, the one place that combines them.
///
/// Screenpipe asks the browser inside its tree walk (`tree/macos.rs`); the capture engine asks here
/// in the walk's gate and again just before a frame is written.
///
/// The browser query (`BrowserPrivacyProbe.isIncognito`, an `osascript` run with no timeout of its
/// own) runs on a global queue and is given `timeout`. A late or failed answer counts as "not
/// private", so the identifier and title checks decide, as the capture-privacy spec says for a
/// failed query. The bound is ours. It never runs on `AXQueue.shared`, so clicks never wait on it.
public final class FrameGate: Sendable {
    public static let defaultTimeout: Duration = .seconds(1)

    private let policy: PrivacyPolicy
    private let probe: BrowserPrivacyProbe
    private let timeout: Duration

    public init(policy: PrivacyPolicy, probe: BrowserPrivacyProbe, timeout: Duration = defaultTimeout) {
        self.policy = policy
        self.probe = probe
        self.timeout = timeout
    }

    /// Blocks the calling thread for at most `timeout`; for the walk gate on the walk queue.
    public func allows(_ target: PrivacyTarget) -> Bool {
        // Cheap checks first: no browser query for a window already refused.
        guard policy.allowsFrame(target) else { return false }
        guard BrowserAutomationTarget.target(forAppName: target.appName)?.appleScriptName != nil else { return true }
        var asked = target
        asked.browserSaysPrivate = browserSaysPrivate(target)
        return policy.allowsFrame(asked)
    }

    /// The same check without blocking the caller's executor.
    public func allows(_ target: PrivacyTarget) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                continuation.resume(returning: allows(target))
            }
        }
    }

    private func browserSaysPrivate(_ target: PrivacyTarget) -> Bool {
        let answer = OSAllocatedUnfairLock(initialState: false)
        let done = DispatchSemaphore(value: 0)
        let (probe, appName, title) = (probe, target.appName, target.windowTitle)
        DispatchQueue.global(qos: .userInitiated).async {
            let incognito = probe.isIncognito(appName: appName, title: title)
            answer.withLock { $0 = incognito }
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout.dispatchInterval) == .success else { return false }
        return answer.withLock { $0 }
    }
}

private extension Duration {
    var dispatchInterval: DispatchTimeInterval {
        let (seconds, attoseconds) = components
        return .nanoseconds(Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000))
    }
}
