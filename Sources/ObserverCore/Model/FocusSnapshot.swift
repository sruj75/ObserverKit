/// What is focused right now.
///
/// `FocusTracker` publishes one on every focus notification. The event tap stamps the latest one on
/// each input, so text, keys, moves and scrolls are attributed to the focus at the moment they
/// happened, not when the consumer reads them.
package struct FocusSnapshot: Sendable, Equatable {
    /// Advances on every publish, even when nothing changed. A clipboard read is kept only if the
    /// generation is the same before and after it.
    package var generation: UInt64
    package var pid: Int32?
    package var appName: String?
    package var windowTitle: String?
    /// The focused window's `AXIdentifier` (private-window tag for frames).
    package var windowIdentifier: String?

    package static let none = FocusSnapshot(generation: 0)

    package init(generation: UInt64, pid: Int32? = nil, appName: String? = nil,
                windowTitle: String? = nil, windowIdentifier: String? = nil) {
        self.generation = generation
        self.pid = pid
        self.appName = appName
        self.windowTitle = windowTitle
        self.windowIdentifier = windowIdentifier
    }

    package var privacyTarget: PrivacyTarget {
        PrivacyTarget(appName: appName, pid: pid, windowTitle: windowTitle, windowIdentifier: windowIdentifier)
    }
}
