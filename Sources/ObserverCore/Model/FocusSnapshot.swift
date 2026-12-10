/// What is focused right now, as screenpipe's `InputFocus`.
///
/// `FocusTracker` publishes one on every focus notification. The event tap stamps the latest one on
/// each input, so text, keys, moves and scrolls are attributed to the focus at the moment they
/// happened, not when the consumer reads them.
public struct FocusSnapshot: Sendable, Equatable {
    /// Advances on every publish, even when nothing changed, as screenpipe stores a new
    /// `InputFocus` on every notification. A clipboard read is kept only if the generation is the
    /// same before and after it (`with_allowed_focus`).
    public var generation: UInt64
    public var pid: Int32?
    public var appName: String?
    public var windowTitle: String?
    /// The focused window's `AXIdentifier` (private-window tag for frames).
    public var windowIdentifier: String?

    public static let none = FocusSnapshot(generation: 0)

    public init(generation: UInt64, pid: Int32? = nil, appName: String? = nil,
                windowTitle: String? = nil, windowIdentifier: String? = nil) {
        self.generation = generation
        self.pid = pid
        self.appName = appName
        self.windowTitle = windowTitle
        self.windowIdentifier = windowIdentifier
    }

    public var privacyTarget: PrivacyTarget {
        PrivacyTarget(appName: appName, pid: pid, windowTitle: windowTitle, windowIdentifier: windowIdentifier)
    }
}
