extension String {
    /// Screenpipe's `truncate` (`platform/macos.rs`): text of at most `maxBytes` UTF-8 bytes is kept
    /// as is; longer text keeps the longest prefix of at most `maxBytes - 3` bytes that ends on a
    /// character (Unicode scalar) boundary, followed by `...`.
    public func truncatedUTF8(maxBytes: Int) -> String {
        guard utf8.count > maxBytes else { return self }
        var used = 0
        let kept = unicodeScalars.prefix { used += UTF8.width($0); return used <= maxBytes - 3 }
        return String(kept) + "..."
    }
}
