import Foundation
@testable import ObserverCore

let testSession = UUID()

func stamp(_ relativeMs: Int64) -> EventStamp {
    EventStamp(
        timestamp: Date(timeIntervalSince1970: 1_800_000_000 + Double(relativeMs) / 1000),
        sessionID: testSession,
        relativeMs: relativeMs
    )
}

func context(_ app: String = "Notes", window: String? = "Doc") -> EventContext {
    EventContext(appName: app, windowTitle: window)
}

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

extension VisualChangeProbe {
    mutating func check(_ image: TestImage, now: ContinuousClock.Instant) -> Bool {
        image.withFrame { check($0, now: now) }
    }

    mutating func seed(_ image: TestImage) {
        image.withFrame { seed($0) }
    }
}
