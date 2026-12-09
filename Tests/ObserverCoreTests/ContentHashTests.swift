import Testing
@testable import ObserverCore

@Suite struct ContentHashTests {
    /// Published FNV-1a 64 test vectors.
    @Test func knownVectors() {
        #expect(ContentHash.of("") == Int64(bitPattern: 0xcbf2_9ce4_8422_2325))
        #expect(ContentHash.of("a") == Int64(bitPattern: 0xaf63_dc4c_8601_ec8c))
        #expect(ContentHash.of("foobar") == Int64(bitPattern: 0x8594_4171_f739_67e8))
    }

    @Test func highBitBecomesNegative() {
        #expect(ContentHash.of("") < 0)
    }

    /// Bytes, not Swift's canonical string equality: precomposed and decomposed "é" hash differently.
    @Test func hashesUTF8Bytes() {
        #expect("\u{E9}" == "e\u{301}")
        #expect(ContentHash.of("\u{E9}") != ContentHash.of("e\u{301}"))
        #expect(ContentHash.of("hello") != ContentHash.of("hello "))
    }
}
