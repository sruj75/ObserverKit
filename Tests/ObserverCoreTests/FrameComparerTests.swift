import Foundation
import Testing
@testable import ObserverCore

/// An owned BGRA test image, lent to the comparer as a `BGRAFrame`.
struct TestImage {
    let width: Int
    let height: Int
    var bytes: [UInt8]

    init(_ width: Int, _ height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                let offset = (y * width + x) * 4
                bytes[offset] = b
                bytes[offset + 1] = g
                bytes[offset + 2] = r
                bytes[offset + 3] = 255
            }
        }
    }

    static func solid(_ width: Int, _ height: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) -> TestImage {
        TestImage(width, height) { _, _ in (r, g, b) }
    }

    /// Screenpipe's `create_gradient_image`.
    static func gradient(_ width: Int, _ height: Int) -> TestImage {
        TestImage(width, height) { x, y in
            (UInt8(Float(x) / Float(width) * 255), UInt8(Float(y) / Float(height) * 255), 128)
        }
    }

    /// Screenpipe's `create_text_pattern_image`: dark "characters" on every other 20 px line.
    static func textPattern(_ width: Int, _ height: Int, seed: Int) -> TestImage {
        TestImage(width, height) { x, y in
            let isTextLine = (y / 20) % 2 == 0
            let isChar = ((x + seed) / 10) % 3 != 0
            return isTextLine && isChar ? (30, 30, 30) : (255, 255, 255)
        }
    }

    func withFrame<T>(_ body: (BGRAFrame) -> T) -> T {
        bytes.withUnsafeBytes { body(BGRAFrame(width: width, height: height, bytesPerRow: width * 4, bytes: $0)) }
    }
}

extension FrameComparer {
    mutating func compare(_ image: TestImage) -> Double {
        image.withFrame { compare($0) }
    }
}

@Suite struct FrameComparerTests {
    // MARK: Ports of screenpipe's `frame_comparison.rs` tests

    @Test func identicalFramesHitTheHash() {
        var comparer = FrameComparer()
        let image = TestImage.solid(100, 100, 50, 50, 50)
        let first = comparer.compare(image)
        let second = comparer.compare(image)
        #expect(first == 1)
        #expect(second == 0)
    }

    @Test func colorChangeChangesTheHash() {
        // Red and blue have different luma but the hash must differ regardless.
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage.solid(100, 100, 255, 0, 0))
        let diff = comparer.compare(TestImage.solid(100, 100, 0, 0, 255))
        #expect(diff > 0)
    }

    @Test func detectsMajorChanges() {
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage.solid(1920, 1080, 0, 0, 0))
        let diff = comparer.compare(TestImage.solid(1920, 1080, 255, 255, 255))
        #expect(diff > 0.5)
    }

    @Test func detectsContentChanges() {
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage.textPattern(1920, 1080, seed: 0))
        let diff = comparer.compare(TestImage.gradient(1920, 1080))
        #expect(diff > 0.01)
    }

    @Test func detectsUltrawideChanges() {
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage.textPattern(5120, 1440, seed: 0))
        let diff = comparer.compare(TestImage.gradient(5120, 1440))
        #expect(diff > 0.01)
    }

    @Test func fullPipeline() {
        var comparer = FrameComparer()
        let frames = [
            TestImage.textPattern(1920, 1080, seed: 0),
            TestImage.textPattern(1920, 1080, seed: 0),
            TestImage.textPattern(1920, 1080, seed: 0),
            TestImage.gradient(1920, 1080),
            TestImage.solid(1920, 1080, 128, 128, 128),
            TestImage.solid(1920, 1080, 128, 128, 128),
            TestImage.solid(1920, 1080, 0, 0, 0),
        ]
        let results = frames.map { comparer.compare($0) }
        #expect(results[0] == 1)
        #expect(results[1] == 0)
        #expect(results[2] == 0)
        #expect(results[3] > 0)
        #expect(results[4] > 0)
        #expect(results[5] == 0)
        #expect(results[6] > 0.3)
    }

    @Test func resetMakesTheNextFrameFirst() {
        var comparer = FrameComparer()
        let image = TestImage.solid(100, 100, 50, 50, 50)
        _ = comparer.compare(image)
        comparer.reset()
        let diff = comparer.compare(image)
        #expect(diff == 1)
    }

    // MARK: Hellinger (ports of `image_compare` 0.4.2 `hellinger_tests`)

    @Test func hellingerVectors() {
        let first = [Double](repeating: 1, count: 256)
        let second = [Double](repeating: 10, count: 256)
        let third = (0..<256).map { $0 < 127 ? 100.0 : 0 }
        #expect(FrameComparer.hellinger(first, first) == 0)
        #expect(abs(FrameComparer.hellinger(first, second)! - 5.1619136559035694e-8) < 1e-12)
        #expect(abs(FrameComparer.hellinger(first, third)! - 0.5437469730039513) < 1e-12)
        #expect(FrameComparer.hellinger(first, [Double](repeating: 0, count: 256)) == nil)
    }

    // MARK: Our cases

    @Test func sizeChangeReturnsOneAndBecomesTheReference() {
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage.solid(100, 100, 0, 0, 0))
        let resized = comparer.compare(TestImage.solid(200, 100, 255, 255, 255))
        let again = comparer.compare(TestImage.solid(200, 100, 255, 255, 255))
        #expect(resized == 1)
        #expect(again == 0)
    }

    @Test func sameHistogramDifferentLayoutIsNoChange() {
        // Histograms ignore position: a swapped half-black/half-white frame differs only by hash.
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage(100, 100) { x, _ in x < 50 ? (0, 0, 0) : (255, 255, 255) })
        let swapped = comparer.compare(TestImage(100, 100) { x, _ in x < 50 ? (255, 255, 255) : (0, 0, 0) })
        #expect(swapped < VisualChangeProbe.threshold)
    }

    @Test func invalidFrameIsIgnored() {
        var comparer = FrameComparer()
        let image = TestImage.solid(8, 8, 50, 50, 50)
        _ = comparer.compare(image)
        let short = image.bytes.withUnsafeBytes {
            comparer.compare(BGRAFrame(width: 8, height: 8, bytesPerRow: 32, bytes: UnsafeRawBufferPointer(rebasing: $0[0..<100])))
        }
        let after = comparer.compare(image)
        #expect(short == 0)
        #expect(after == 0)
    }

    @Test func rowPaddingIsSkipped() {
        // A 4x4 frame with 8 bytes of padding per row compares equal to the unpadded one.
        let plain = TestImage.gradient(4, 4)
        var padded = [UInt8]()
        for row in 0..<4 {
            padded += plain.bytes[(row * 16)..<(row * 16 + 16)] + [UInt8](repeating: 7, count: 8)
        }
        var comparer = FrameComparer()
        _ = comparer.compare(plain)
        let diff = padded.withUnsafeBytes { comparer.compare(BGRAFrame(width: 4, height: 4, bytesPerRow: 24, bytes: $0)) }
        #expect(diff == 0)
    }
}
