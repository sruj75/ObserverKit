/// Hash of a frame's window text, used for dedup and stored in `frames.content_hash`.
///
/// FNV-1a 64 over the UTF-8 bytes, as a bit-cast `Int64`. Screenpipe uses Rust's `DefaultHasher`,
/// whose values are not stable across releases; Swift's `Hasher` is seeded per process. FNV-1a is
/// stable, and dedup only compares hashes for equality, so behavior is the same.
public enum ContentHash {
    public static func of(_ text: String) -> Int64 {
        var hash = FNV1a()
        for byte in text.utf8 {
            hash.combine(byte)
        }
        return Int64(bitPattern: hash.value)
    }
}

/// Incremental FNV-1a 64. Used where screenpipe hashes with `DefaultHasher` and only equality matters.
struct FNV1a {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ byte: UInt8) {
        value ^= UInt64(byte)
        value = value &* 0x0000_0100_0000_01b3
    }
}
