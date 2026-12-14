import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import ObserverCore
import UniformTypeIdentifiers
import VideoToolbox

/// One screenshot of a display at its native pixel size: a 32-bit BGRA pixel buffer from
/// ScreenCaptureKit, kept without copying.
///
/// The buffer is read-only once delivered, so passing it between threads is safe.
package struct CapturedFrame: @unchecked Sendable {
    package let pixelBuffer: CVPixelBuffer
    package let displayID: CGDirectDisplayID
    /// The display's bounds in global points, for mapping a window onto the image.
    package let displayFrame: ScreenRect
    package let capturedAt: Date

    package var width: Int { CVPixelBufferGetWidth(pixelBuffer) }
    package var height: Int { CVPixelBufferGetHeight(pixelBuffer) }

    /// Lends the pixels as a `BGRAFrame` for `FrameComparer`/`VisualChangeProbe`; nil when the
    /// buffer can't be locked.
    package func withBGRA<R>(_ body: (BGRAFrame) throws -> R) rethrows -> R? {
        guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let bytes = UnsafeRawBufferPointer(start: base, count: CVPixelBufferGetDataSize(pixelBuffer))
        return try body(BGRAFrame(width: width, height: height, bytesPerRow: bytesPerRow, bytes: bytes))
    }

    /// The pixels as a `CGImage`, for OCR and the JPEG.
    package func cgImage() -> CGImage? {
        var image: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &image)
        return image
    }
}

/// Encodes the stored screenshot: scaled to at most 1920 px wide (bilinear), JPEG quality 0.8.
package enum JPEGEncoder {
    package static let quality = 0.8

    package static func encode(_ image: CGImage, maxWidth: Int = DisplayGeometry.maxSnapshotWidth) -> Data? {
        let size = DisplayGeometry.snapshotSize(width: image.width, height: image.height, maxWidth: maxWidth)
        let output: CGImage
        if size.width == image.width && size.height == image.height {
            output = image
        } else {
            guard let context = CGContext(
                data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
            else { return nil }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
            guard let scaled = context.makeImage() else { return nil }
            output = scaled
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, output, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

extension CapturedFrame: CaptureShot {
    package func jpeg() async -> Data? {
        let frame = self
        return await Task.detached(priority: .utility) { frame.cgImage().flatMap { JPEGEncoder.encode($0) } }.value
    }
}
