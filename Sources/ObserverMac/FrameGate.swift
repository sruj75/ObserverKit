import Foundation
import ObserverCore

/// Whether a window may be captured into a frame: `PrivacyPolicy.allowsFrame` with the browser's
/// incognito answer filled in, the one place that combines them.
///
/// Screenpipe asks the browser synchronously inside its tree walk (`tree/macos.rs`), with no
/// timeout beyond `osascript`'s own; so does `allows` on the walk queue. The capture engine asks
/// again just before a frame is written, through the async variant. It never runs on
/// `AXQueue.shared`, so clicks never wait on a browser.
public final class FrameGate: Sendable {
    private let policy: PrivacyPolicy
    private let probe: BrowserPrivacyProbe

    public init(policy: PrivacyPolicy, probe: BrowserPrivacyProbe) {
        self.policy = policy
        self.probe = probe
    }

    /// Blocks while the browser answers; for the walk gate on the walk queue.
    public func allowsBlocking(_ target: PrivacyTarget) -> Bool {
        // Cheap checks first: no browser query for a window already refused.
        guard policy.allowsFrame(target) else { return false }
        var asked = target
        asked.browserSaysPrivate = probe.isIncognito(appName: target.appName, title: target.windowTitle)
        return policy.allowsFrame(asked)
    }

    /// The same check off the caller's executor.
    public func allows(_ target: PrivacyTarget) async -> Bool {
        await DispatchQueue.global(qos: .userInitiated).perform { [self] in allowsBlocking(target) }
    }
}
