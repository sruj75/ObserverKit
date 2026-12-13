import Foundation

/// Screen-space bounds of an Accessibility element, stored as JSON in `ui_events.element_bounds`.
package struct ElementBounds: Sendable, Equatable, Codable {
    package var x: Double
    package var y: Double
    package var width: Double
    package var height: Double

    package init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// One container in an element's ancestor chain (`AXWindow`, `AXGroup`, `AXToolbar`, ...).
package struct AncestorHop: Sendable, Equatable, Codable {
    package var role: String
    /// The container's title, or its description when it has no title.
    package var name: String?

    package init(role: String, name: String? = nil) {
        self.role = role
        self.name = name
    }
}

/// The Accessibility element an event refers to: the clicked element, or the focused one for `window_focus`.
package struct ElementContext: Sendable, Equatable {
    /// UTF-8 byte limits.
    package static let maxNameBytes = 200
    package static let maxDescriptionBytes = 200
    package static let maxClickValueBytes = 500
    package static let maxFocusedValueBytes = 1000
    package static let maxAncestorHops = 12
    package static let maxAncestorNameLength = 80

    package let role: String
    package let name: String?
    package let value: String?
    package let description: String?
    package let bounds: ElementBounds?
    /// The element's containers as stored in `element_ancestors` (see `init`).
    package let ancestors: [AncestorHop]

    /// Name, description and value are truncated by UTF-8 bytes, then `redact` runs on the
    /// truncated value and on each ancestor name. Use `maxValueBytes: maxFocusedValueBytes` for the
    /// focused element of `app_switch` and `window_focus` events.
    ///
    /// `ancestors` arrives nearest container first (walking `AXParent` upward) and is stored root
    /// first. Above `maxAncestorHops` the middle is dropped, keeping half nearest the root and the
    /// rest nearest the element. Each name is trimmed, capped at 80 characters and dropped when empty.
    package init(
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
    package static let passwordFieldName = "[password field]"

    /// A password field (`PrivacyPolicy.isPasswordField`) as recorded: role, bounds and
    /// "[password field]" only. Value, description and ancestors are dropped, because surrounding
    /// container names often reveal the site or account.
    package static func passwordField(role: String, bounds: ElementBounds?) -> ElementContext {
        ElementContext(role: role, name: passwordFieldName, bounds: bounds)
    }
}
