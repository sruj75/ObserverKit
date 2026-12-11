extension String {
    /// The longest prefix of at most `maxBytes` UTF-8 bytes that ends on a character (Unicode
    /// scalar) boundary, without a marker. Screenpipe's `max_text_length` cap for walk text.
    public func prefixUTF8(maxBytes: Int) -> String {
        guard utf8.count > maxBytes else { return self }
        var used = 0
        return String(unicodeScalars.prefix { used += UTF8.width($0); return used <= maxBytes })
    }

    /// Screenpipe's `truncate` (`platform/macos.rs`): text of at most `maxBytes` UTF-8 bytes is kept
    /// as is; longer text keeps `prefixUTF8(maxBytes: maxBytes - 3)` followed by `...`.
    public func truncatedUTF8(maxBytes: Int) -> String {
        guard utf8.count > maxBytes else { return self }
        return prefixUTF8(maxBytes: Swift.max(0, maxBytes - 3)) + "..."
    }
}
