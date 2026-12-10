import CoreGraphics
import Foundation
import ObserverCore
import Vision

/// On-device OCR of the focused window's part of a screenshot, as screenpipe's Apple Vision path
/// (`apple.rs`) and its window crop (`paired_capture.rs`).
///
/// - The native-size frame is cropped to the focused window (`DisplayGeometry.windowCrop`; the
///   whole frame when the window is missing, tiny, or covers the screen).
/// - `VNRecognizeTextRequest` at Vision's default (accurate) level with language correction off,
///   as screenpipe; no confidence filter.
/// - Each observation's top candidate is one line. Lines are joined with "\n". Screenpipe joins
///   them with nothing, which fuses the last word of one line with the first of the next and
///   breaks full-text search.
/// - Gutter digit runs are stripped (`OCRText.stripGutterNoise`).
///
/// One recognition runs at a time, on a utility queue, like screenpipe's OCR semaphore.
public final class TextRecognizer: Sendable {
    private let queue = DispatchQueue(label: "com.neuroprod.observer.ocr", qos: .utility)

    public init() {}

    /// The text in `frame` within `window` (global points); nil when recognition failed.
    public func recognize(_ frame: CapturedFrame, window: ScreenRect?) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.recognizeNow(frame, window: window))
            }
        }
    }

    static func recognizeNow(_ frame: CapturedFrame, window: ScreenRect?) -> String? {
        guard var image = frame.cgImage() else { return nil }
        if let crop = DisplayGeometry.windowCrop(
            window: window, display: frame.displayFrame, imageWidth: image.width, imageHeight: image.height),
           let cropped = image.cropping(to: CGRect(x: crop.x, y: crop.y, width: crop.width, height: crop.height)) {
            image = cropped
        }
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return nil
        }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.filter { !$0.isEmpty }
        return OCRText.stripGutterNoise(lines.joined(separator: "\n"))
    }
}
