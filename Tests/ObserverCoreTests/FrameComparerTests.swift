import Foundation
import Testing
@testable import ObserverCore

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

    /// Port of `test_downscale_hash_preserves_color_changes`, plus a pair with equal luma.
    @Test func colorHashCoversColorNotJustLuma() {
        func hash(_ image: TestImage) -> UInt64 { image.withFrame { FrameComparer.thumbnail(of: $0).colorHash } }
        #expect(hash(.solid(100, 100, 255, 0, 0)) != hash(.solid(100, 100, 0, 0, 255)))
        // Blue and dark gray both have luma 18, so only the hash tells them apart.
        let blue = TestImage.solid(8, 8, 0, 0, 255), gray = TestImage.solid(8, 8, 18, 18, 18)
        #expect(blue.withFrame { FrameComparer.thumbnail(of: $0).histogram } == gray.withFrame { FrameComparer.thumbnail(of: $0).histogram })
        #expect(hash(blue) != hash(gray))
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
        let text = TestImage.textPattern(1920, 1080, seed: 0)
        let gray = TestImage.solid(1920, 1080, 128, 128, 128)
        let frames = [text, text, text, .gradient(1920, 1080), gray, gray, .solid(1920, 1080, 0, 0, 0)]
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
        // Histograms ignore position: swapped halves differ only in the hash, so the distance is 0.
        var comparer = FrameComparer()
        _ = comparer.compare(TestImage(8, 8) { x, _ in x < 4 ? (0, 0, 0) : (255, 255, 255) })
        let swapped = comparer.compare(TestImage(8, 8) { x, _ in x < 4 ? (255, 255, 255) : (0, 0, 0) })
        #expect(swapped == 0)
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
        // 16x16 samples a 4x4 thumbnail from rows 0, 4, 8 and 12, so a wrong stride reads padding.
        let plain = TestImage.gradient(16, 16)
        let rowBytes = 16 * 4
        var padded = [UInt8]()
        for row in 0..<16 {
            padded += plain.bytes[(row * rowBytes)..<((row + 1) * rowBytes)] + [UInt8](repeating: 0xFF, count: 16)
        }
        let expected = plain.withFrame { FrameComparer.thumbnail(of: $0) }
        let honored = padded.withUnsafeBytes {
            FrameComparer.thumbnail(of: BGRAFrame(width: 16, height: 16, bytesPerRow: rowBytes + 16, bytes: $0))
        }
        let ignored = padded.withUnsafeBytes {
            FrameComparer.thumbnail(of: BGRAFrame(width: 16, height: 16, bytesPerRow: rowBytes, bytes: $0))
        }
        #expect(honored.colorHash == expected.colorHash)
        #expect(ignored.colorHash != expected.colorHash)
    }
}
