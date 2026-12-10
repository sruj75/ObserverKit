import Foundation

/// Cleanup of OCR output before it is stored.
public enum OCRText {
    /// Screenpipe's gutter regex: 30 or more digits, each optionally followed by whitespace.
    nonisolated(unsafe) private static let gutter = /(?:\d\s*){30,}/

    /// Screenpipe's `strip_gutter_noise`: an editor's line-number gutter OCRs as one long digit run
    /// ("93154155156157…") that would dominate search; real text rarely has 30 digits in a row.
    /// Each run becomes a single space.
    public static func stripGutterNoise(_ text: String) -> String {
        text.replacing(gutter, with: " ")
    }
}
