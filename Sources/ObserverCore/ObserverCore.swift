/// Pure capture logic and storage for ObserverKit.
/// This module must stay free of AppKit, Accessibility, CoreGraphics and ScreenCaptureKit imports
/// so `swift test` can cover it without any macOS permissions.
package enum ObserverCore {
    package static let version = "0.1.0"
}
