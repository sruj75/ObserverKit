/// Hash of a frame's window text, used for dedup and stored in `frames.content_hash`.
///
/// FNV-1a 64 over the UTF-8 bytes, as a bit-cast `Int64`. Stable across launches, unlike Swift's
/// per-process seeded `Hasher`, so stored hashes stay comparable.
package enum ContentHash {
    package static func of(_ text: String) -> Int64 {
        var hash = FNV1a()
        for byte in text.utf8 {
            hash.combine(byte)
        }
        return Int64(bitPattern: hash.value)
    }
}

/// Incremental FNV-1a 64, for hashes compared only for equality.
struct FNV1a {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ byte: UInt8) {
        value ^= UInt64(byte)
        value = value &* 0x0000_0100_0000_01b3
    }
}
