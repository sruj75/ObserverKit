/// Reads the pasteboard so its content is labeled with the right change: a port of screenpipe's
/// `stable_snapshot` (`clipboard_delivery.rs`).
public enum StableRead {
    /// Screenpipe's retry count.
    public static let maxAttempts = 3

    /// Reads the change count, the content, and the change count again, up to `maxAttempts` times,
    /// and returns the first read whose counts match. Nil when the pasteboard kept changing.
    public static func read<Content>(
        changeCount: () -> Int, content: () -> Content, maxAttempts: Int = maxAttempts
    ) -> (changeCount: Int, content: Content)? {
        for _ in 0..<maxAttempts {
            let before = changeCount()
            let value = content()
            if changeCount() == before { return (before, value) }
        }
        return nil
    }
}
