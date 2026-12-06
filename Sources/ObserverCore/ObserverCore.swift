/// Pure capture logic and storage for Neuroprod Observer.
/// This module must stay free of AppKit, Accessibility, CoreGraphics and ScreenCaptureKit imports
/// so `swift test` can cover it without any macOS permissions.
public enum ObserverCore {
    public static let version = "0.1.0"
}
