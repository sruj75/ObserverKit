import ApplicationServices
import ObserverCore

/// An Accessibility element with typed attribute reads.
///
/// `AXUIElement` is an immutable IPC handle, so it is safe to pass between threads. Click
/// resolution and focused-element reads run on `AXQueue.shared` (screenpipe's `AX_QUERY_LOCK`) and
/// window walks on `AXQueue.walk`; the focused app and window reads and observer setup use
/// neither, as in screenpipe.
struct AXElement: @unchecked Sendable, Equatable {
    let ref: AXUIElement

    init(_ ref: AXUIElement) {
        self.ref = ref
    }

    /// Screenpipe's `AX_METADATA_TIMEOUT_SECS`: per-element cap for click, focus and URL reads.
    static let metadataTimeout: Float = 0.1
    /// Screenpipe's `element_timeout_secs` for the window text walk.
    static let walkTimeout: Float = 0.2
    /// Screenpipe's `AX_DEFAULT_TIMEOUT_SECS`, set once on the system-wide element.
    static let defaultTimeout: Float = 1.0

    static var systemWide: AXElement { AXElement(AXUIElementCreateSystemWide()) }

    static func application(_ pid: pid_t) -> AXElement {
        AXElement(AXUIElementCreateApplication(pid))
    }

    /// Sets the process-wide default messaging timeout (screenpipe's `ensure_global_ax_timeout`),
    /// so an element without its own timeout never waits the ~6 s system default.
    static let ensureGlobalTimeout: Void = {
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), defaultTimeout)
    }()

    /// Caps how long each read of this element may wait on its app.
    @discardableResult
    func withTimeout(_ seconds: Float = metadataTimeout) -> AXElement {
        AXUIElementSetMessagingTimeout(ref, seconds)
        return self
    }

    static func == (lhs: AXElement, rhs: AXElement) -> Bool {
        CFEqual(lhs.ref, rhs.ref)
    }

    // MARK: Reads

    func value(_ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    /// A string attribute; nil unless the value is a `CFString`.
    func string(_ attribute: String) -> String? {
        Self.string(from: value(attribute))
    }

    func bool(_ attribute: String) -> Bool? {
        guard let value = value(attribute), CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    func element(_ attribute: String) -> AXElement? {
        Self.element(from: value(attribute))
    }

    func elements(_ attribute: String) -> [AXElement] {
        guard let value = value(attribute), CFGetTypeID(value) == CFArrayGetTypeID() else { return [] }
        return (value as! [AnyObject]).compactMap { Self.element(from: $0) }
    }

    var role: String? { string(kAXRoleAttribute) }
    var children: [AXElement] { elements(kAXChildrenAttribute) }
    var parent: AXElement? { element(kAXParentAttribute) }

    var pid: pid_t? {
        var pid: pid_t = 0
        return AXUIElementGetPid(ref, &pid) == .success ? pid : nil
    }

    /// `AXPosition` + `AXSize` in global screen points (screenpipe's `get_element_bounds`).
    var frame: ScreenRect? {
        guard let position = point(kAXPositionAttribute), let size = size(kAXSizeAttribute) else { return nil }
        return ScreenRect(CGRect(origin: position, size: size))
    }

    var bounds: ElementBounds? {
        frame.map { ElementBounds(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
    }

    private func point(_ attribute: String) -> CGPoint? {
        guard let value = value(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    private func size(_ attribute: String) -> CGSize? {
        guard let value = value(attribute), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var size = CGSize.zero
        return AXValueGetValue(value as! AXValue, .cgSize, &size) ? size : nil
    }

    /// Several attributes in one IPC round trip (`AXUIElementCopyMultipleAttributeValues`, as
    /// screenpipe's walker). Results line up with `attributes`; a missing one is nil. Nil when
    /// the whole read failed.
    func batch(_ attributes: [String]) -> [CFTypeRef?]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(ref, attributes as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let array = values as? [AnyObject], array.count == attributes.count
        else { return nil }
        // Missing attributes come back as AXValue-wrapped errors.
        return array.map { value in
            if CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetType(value as! AXValue) == .axError { return nil }
            return value
        }
    }

    // MARK: Writes

    @discardableResult
    func set(_ attribute: String, _ value: Bool) -> Bool {
        AXUIElementSetAttributeValue(ref, attribute as CFString, (value ? kCFBooleanTrue : kCFBooleanFalse)) == .success
    }

    // MARK: Hit testing

    /// The element at a global point, asked of this element (the system-wide element for clicks).
    func element(at x: Double, _ y: Double) -> AXElement? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(ref, Float(x), Float(y), &hit) == .success, let hit else { return nil }
        return AXElement(hit)
    }

    /// The WindowServer id of a window element (private `_AXUIElementGetWindow`, which screenpipe
    /// also uses to match a click's receiver window).
    var windowID: CGWindowID? {
        var id: CGWindowID = 0
        return _AXUIElementGetWindow(ref, &id) == .success ? id : nil
    }

    // MARK: Conversions

    static func string(from value: CFTypeRef?) -> String? {
        guard let value, CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return (value as! CFString) as String
    }

    /// `AXURL` comes back as a `CFString` or a `CFURL` (screenpipe's `get_url_attr`).
    static func urlString(from value: CFTypeRef?) -> String? {
        guard let value else { return nil }
        if CFGetTypeID(value) == CFStringGetTypeID() { return (value as! CFString) as String }
        if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! URL).absoluteString }
        return nil
    }

    static func element(from value: CFTypeRef?) -> AXElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return AXElement(value as! AXUIElement)
    }
}

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ id: UnsafeMutablePointer<CGWindowID>) -> AXError

/// Attribute names without an `ApplicationServices` constant.
enum AXAttribute {
    static let identifier = "AXIdentifier"
    static let url = "AXURL"
    static let document = "AXDocument"
    static let manualAccessibility = "AXManualAccessibility"
    static let enhancedUserInterface = "AXEnhancedUserInterface"
    static let editable = "AXEditable"
}

extension ScreenRect {
    init(_ rect: CGRect) {
        self.init(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
    }
}
