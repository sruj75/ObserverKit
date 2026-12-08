import Foundation

/// Screen-space bounds of an Accessibility element, stored as JSON in `ui_events.element_bounds`.
public struct ElementBounds: Sendable, Equatable, Codable {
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
}

/// One container in an element's ancestor chain (`AXWindow`, `AXGroup`, `AXToolbar`, ...).
public struct AncestorHop: Sendable, Equatable, Codable {
    public var role: String
    /// The container's title, or its description when it has no title.
    public var name: String?

    public init(role: String, name: String? = nil) {
        self.role = role
        self.name = name
    }
}

/// The Accessibility element an event refers to: the clicked element, or the focused one for `window_focus`.
public struct ElementContext: Sendable, Equatable {
    /// Byte limits screenpipe applies when it reads an element.
    public static let maxNameBytes = 200
    public static let maxDescriptionBytes = 200
    public static let maxClickValueBytes = 500
    public static let maxFocusedValueBytes = 1000
    /// Ancestor chain limits from screenpipe's `ancestors_to_json` and its click path.
    public static let maxAncestorHops = 12
    public static let maxAncestorNameLength = 80

    public let role: String
    public let name: String?
    public let value: String?
    public let description: String?
    public let bounds: ElementBounds?
    /// The element's containers as stored in `element_ancestors`: root first, at most
    /// `maxAncestorHops`, names redacted, trimmed and capped (see `init`).
    public let ancestors: [AncestorHop]

    /// Applies screenpipe's processing order: name, description and value are truncated by UTF-8
    /// bytes, then `redact` (PII removal, `PIIRedactor.redact` by default) runs on the truncated
    /// value and on each ancestor name.
    /// Use `maxValueBytes: maxFocusedValueBytes` for the focused element of `app_switch` and
    /// `window_focus` events.
    ///
    /// `ancestors` is the chain as collected walking `AXParent` upward, nearest container first.
    /// It is stored the way screenpipe's `ancestors_to_json` writes it: root first; above
    /// `maxAncestorHops`, the middle is dropped, keeping half nearest the root and the rest nearest
    /// the element; each name is redacted, trimmed, limited to 80 characters, and dropped when empty.
    public init(
        role: String,
        name: String? = nil,
        value: String? = nil,
        description: String? = nil,
        bounds: ElementBounds? = nil,
        ancestors: [AncestorHop] = [],
        maxValueBytes: Int = maxClickValueBytes,
        redact: (String) -> String = PIIRedactor.redact
    ) {
        self.role = role
        self.name = name?.truncatedUTF8(maxBytes: Self.maxNameBytes)
        self.value = value.map { redact($0.truncatedUTF8(maxBytes: maxValueBytes)) }
        self.description = description?.truncatedUTF8(maxBytes: Self.maxDescriptionBytes)
        self.bounds = bounds
        var chain = ancestors.reversed().map { hop in
            let name = hop.name
                .map { redact($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .flatMap { $0.isEmpty ? nil : String($0.unicodeScalars.prefix(Self.maxAncestorNameLength)) }
            return AncestorHop(role: hop.role, name: name)
        }
        if chain.count > Self.maxAncestorHops {
            let head = Self.maxAncestorHops / 2
            chain = Array(chain.prefix(head) + chain.suffix(Self.maxAncestorHops - head))
        }
        self.ancestors = chain
    }

    /// The stored name of a password field.
    public static let passwordFieldName = "[password field]"

    /// A password field (`PrivacyPolicy.isPasswordField`) as recorded: role, bounds and
    /// "[password field]" only. Value, description and ancestors are dropped, because surrounding
    /// container names often reveal the site or account.
    public static func passwordField(role: String, bounds: ElementBounds?) -> ElementContext {
        ElementContext(role: role, name: passwordFieldName, bounds: bounds)
    }
}
