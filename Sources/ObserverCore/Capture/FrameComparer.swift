/// A borrowed 32-bit BGRA image, as ScreenCaptureKit delivers it. `bytes` is valid only for the call
/// it is passed to; nothing here keeps it.
public struct BGRAFrame {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let bytes: UnsafeRawBufferPointer

    public init(width: Int, height: Int, bytesPerRow: Int, bytes: UnsafeRawBufferPointer) {
        self.width = width
        self.height = height
        self.bytesPerRow = bytesPerRow
        self.bytes = bytes
    }

    /// Whether the dimensions are positive and `bytes` covers every row.
    var isValid: Bool {
        width > 0 && height > 0 && bytesPerRow >= width * 4
            && bytes.count >= (height - 1) * bytesPerRow + width * 4
    }
}

/// How much a frame differs from the previous one, for the `visual_change` trigger.
///
/// Port of screenpipe's `FrameComparer` with `FrameComparisonConfig::max_performance()`:
/// - Downscale by 4 with nearest sampling into a grayscale thumbnail (luma as the `image` crate's
///   `rgb_to_luma`: `(2126 r + 7152 g + 722 b) / 10000`, truncated).
/// - If the sampled colors hash the same as the previous frame's, the difference is 0.
/// - The first frame, or one whose thumbnail size differs, returns 1 and becomes the reference.
/// - Otherwise the difference is the Hellinger distance between the two thumbnails' 256-bin
///   grayscale histograms (`image_compare` 0.4 `gray_similarity_histogram(Metric::Hellinger, …)`).
///
/// Each comparison makes the new frame the reference. The color hash is FNV-1a instead of
/// screenpipe's `DefaultHasher`; only equality is used.
public struct FrameComparer: Sendable {
    /// Screenpipe's `max_performance().downscale_factor`.
    public static let downscaleFactor = 4

    /// A frame reduced to what comparison needs.
    struct Thumbnail {
        var width: Int
        var height: Int
        var colorHash: UInt64
        var histogram: [Double]
    }

    private var reference: Thumbnail?

    public init() {}

    /// The difference from the previous frame: 0 (identical) to 1 (completely different, or no
    /// previous frame). An invalid frame returns 0 and leaves the reference unchanged, as screenpipe
    /// does when it cannot build a thumbnail.
    public mutating func compare(_ frame: BGRAFrame) -> Double {
        guard frame.isValid else { return 0 }
        let current = Self.thumbnail(of: frame)
        guard let previous = reference else {
            reference = current
            return 1
        }
        if previous.colorHash == current.colorHash { return 0 }
        reference = current
        guard previous.width == current.width, previous.height == current.height else { return 1 }
        return Self.hellinger(previous.histogram, current.histogram) ?? 1
    }

    /// Forgets the reference, so the next frame returns 1 (screenpipe's `reset`).
    public mutating func reset() {
        reference = nil
    }

    static func thumbnail(of frame: BGRAFrame) -> Thumbnail {
        let width = max(frame.width / downscaleFactor, 1)
        let height = max(frame.height / downscaleFactor, 1)
        var hash = FNV1a()
        var histogram = [Double](repeating: 0, count: 256)
        for y in 0..<height {
            let row = (y * frame.height / height) * frame.bytesPerRow
            for x in 0..<width {
                let offset = row + (x * frame.width / width) * 4
                let b = frame.bytes[offset], g = frame.bytes[offset + 1]
                let r = frame.bytes[offset + 2], a = frame.bytes[offset + 3]
                // Hashed in RGBA order, as screenpipe hashes `pixel.0`.
                hash.combine(r); hash.combine(g); hash.combine(b); hash.combine(a)
                let luma = (2126 * Int(r) + 7152 * Int(g) + 722 * Int(b)) / 10000
                histogram[luma] += 1
            }
        }
        return Thumbnail(width: width, height: height, colorHash: hash.value, histogram: histogram)
    }

    /// `image_compare`'s `hellinger`: `sqrt(1 - Σ sqrt(h1·h2) / sqrt(Σh1 · Σh2))`, or nil when either
    /// histogram is empty.
    static func hellinger(_ first: [Double], _ second: [Double]) -> Double? {
        let coefficient = zip(first, second).reduce(0) { $0 + ($1.0 * $1.1).squareRoot() }
        let normalization = (first.reduce(0, +) * second.reduce(0, +)).squareRoot()
        guard normalization != 0 else { return nil }
        return (1 - coefficient / normalization).squareRoot()
    }
}
