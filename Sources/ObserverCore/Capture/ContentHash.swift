/// Hash of a frame's window text, used for dedup and stored in `frames.content_hash`.
///
/// FNV-1a 64 over the UTF-8 bytes, as a bit-cast `Int64`. Screenpipe uses Rust's `DefaultHasher`,
/// whose values are not stable across releases; Swift's `Hasher` is seeded per process. FNV-1a is
/// stable, and dedup only compares hashes for equality, so behavior is the same.
public enum ContentHash {
    private static let offsetBasis: UInt64 = 0xcbf2_9ce4_8422_2325
    private static let prime: UInt64 = 0x0000_0100_0000_01b3

    public static func of(_ text: String) -> Int64 {
        var hash = offsetBasis
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        return Int64(bitPattern: hash)
    }
}
