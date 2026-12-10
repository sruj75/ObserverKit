/// A rectangle in global screen points (origin at the top-left of the primary display), as
/// Accessibility and `CGDisplayBounds` report them. Plain values, so `ObserverCore` stays free of
/// CoreGraphics.
public struct ScreenRect: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    /// Half-open containment `[x, x+w) × [y, y+h)`, so adjacent displays don't share a seam.
    public func contains(x px: Double, y py: Double) -> Bool {
        px >= x && px < x + width && py >= y && py < y + height
    }

    var isUsable: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }
}

/// A region of a captured image, in pixels from its top-left corner.
public struct PixelRect: Sendable, Equatable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Display and image geometry for screen capture, ported from screenpipe.
public enum DisplayGeometry {
    /// The display that owns a window: the one containing the window's center, with half-open edges
    /// (screenpipe's `focused_window_is_on_monitor`). Nil for a missing or degenerate window.
    public static func display<ID>(owning window: ScreenRect?, displays: [(id: ID, frame: ScreenRect)]) -> ID? {
        guard let window, window.isUsable else { return nil }
        return display(at: window.x + window.width / 2, window.y + window.height / 2, displays: displays)
    }

    /// The first display containing a point, with half-open edges (screenpipe's `pick_monitor`,
    /// used with the cursor when there is no focused window).
    public static func display<ID>(at x: Double, _ y: Double, displays: [(id: ID, frame: ScreenRect)]) -> ID? {
        displays.first { $0.frame.contains(x: x, y: y) }?.id
    }

    /// A display's native size in pixels: its size in points times its pixel scale, rounded
    /// (screenpipe's `display_configuration`). Nil when either side is 0 or above 16384.
    public static func nativePixelSize(points: ScreenRect, scale: Double) -> (width: Int, height: Int)? {
        let width = (points.width * scale).rounded()
        let height = (points.height * scale).rounded()
        guard width > 0, height > 0, width <= 16384, height <= 16384 else { return nil }
        return (Int(width), Int(height))
    }

    /// Screenpipe's `max_snapshot_width`.
    public static let maxSnapshotWidth = 1920

    /// The stored JPEG's size: unchanged up to `maxWidth`, else `maxWidth` wide with the height
    /// scaled to keep the aspect ratio, rounded and at least 1 (the `image` crate's resize, which
    /// screenpipe's `snapshot_writer` uses).
    public static func snapshotSize(width: Int, height: Int, maxWidth: Int = maxSnapshotWidth) -> (width: Int, height: Int) {
        guard maxWidth > 0, width > maxWidth else { return (width, height) }
        let scaled = (Double(height) * Double(maxWidth) / Double(width)).rounded()
        return (maxWidth, max(1, Int(scaled)))
    }

    /// Screenpipe's `MIN_WINDOW_CROP_PX`.
    public static let minWindowCropPixels = 64

    /// The pixel region of a captured display image showing the focused window, for OCR. The
    /// window is normalized to the display (both in points), scaled to the image's pixels and
    /// rounded (`normalized_window_bounds` and the capture loop's scaling), then clamped to the
    /// image (`clamp_window_crop`). Nil means "use the whole image": no usable window, a crop under
    /// 64 px on either side after clamping, or a window covering the whole image.
    public static func windowCrop(window: ScreenRect?, display: ScreenRect, imageWidth: Int, imageHeight: Int) -> PixelRect? {
        guard let window, window.isUsable, display.isUsable, imageWidth > 0, imageHeight > 0 else { return nil }
        let x = Int(((window.x - display.x) / display.width * Double(imageWidth)).rounded())
        let y = Int(((window.y - display.y) / display.height * Double(imageHeight)).rounded())
        let width = Int((window.width / display.width * Double(imageWidth)).rounded())
        let height = Int((window.height / display.height * Double(imageHeight)).rounded())
        return clampCrop(x: x, y: y, width: width, height: height, imageWidth: imageWidth, imageHeight: imageHeight)
    }

    /// Screenpipe's `clamp_window_crop`.
    static func clampCrop(x: Int, y: Int, width: Int, height: Int, imageWidth: Int, imageHeight: Int) -> PixelRect? {
        guard imageWidth > 0, imageHeight > 0 else { return nil }
        let x0 = max(x, 0)
        let y0 = max(y, 0)
        let x1 = min(max(x + width, 0), imageWidth)
        let y1 = min(max(y + height, 0), imageHeight)
        guard x0 < x1, y0 < y1 else { return nil }
        let (w, h) = (x1 - x0, y1 - y0)
        guard w >= minWindowCropPixels, h >= minWindowCropPixels else { return nil }
        if x0 == 0 && y0 == 0 && w == imageWidth && h == imageHeight { return nil }
        return PixelRect(x: x0, y: y0, width: w, height: h)
    }
}
