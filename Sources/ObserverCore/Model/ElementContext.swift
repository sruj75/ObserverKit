import Foundation

/// Screen-space bounds of an Accessibility element, stored as JSON in `ui_events.element_bounds`.
public struct ElementBounds: Sendable, Equatable {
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

    /// `{"x":10.0,"y":30.0,"width":100.0,"height":20.0}`, as screenpipe's `to_db_insert` writes it:
    /// keys in this order, every number a JSON float.
    public var jsonString: String {
        let fields = [("x", x), ("y", y), ("width", width), ("height", height)]
        let body = fields.map { "\"\($0.0)\":\(ScreenpipeJSON.number($0.1))" }.joined(separator: ",")
        return "{\(body)}"
    }
}

/// One container in an element's ancestor chain (`AXWindow`, `AXGroup`, `AXToolbar`, ...).
public struct AncestorHop: Sendable, Equatable {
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
    static let maxAncestorNameLength = 80

    public let role: String
    public let name: String?
    public let value: String?
    public let description: String?
    public let bounds: ElementBounds?
    /// Containers as collected walking `AXParent` upward, nearest first; stored as
    /// `ancestorsJSON(leafFirst:)` in `element_ancestors`.
    public let ancestors: [AncestorHop]

    /// Applies screenpipe's processing order: name, description and value are truncated by UTF-8
    /// bytes, then `redact` (PII removal) runs on the truncated value and on each ancestor name.
    /// Use `maxValueBytes: maxFocusedValueBytes` for the focused element of `app_switch` and
    /// `window_focus` events.
    public init(
        role: String,
        name: String? = nil,
        value: String? = nil,
        description: String? = nil,
        bounds: ElementBounds? = nil,
        ancestors: [AncestorHop] = [],
        maxValueBytes: Int = maxClickValueBytes,
        redact: (String) -> String = { $0 }
    ) {
        self.role = role
        self.name = name?.truncatedUTF8(maxBytes: Self.maxNameBytes)
        self.value = value.map { redact($0.truncatedUTF8(maxBytes: maxValueBytes)) }
        self.description = description?.truncatedUTF8(maxBytes: Self.maxDescriptionBytes)
        self.bounds = bounds
        self.ancestors = ancestors.map { AncestorHop(role: $0.role, name: $0.name.map(redact)) }
    }

    /// Port of screenpipe's `ancestors_to_json`: takes the chain as collected walking `AXParent`
    /// upward (nearest container first) and returns it root-first, e.g.
    /// `[{"role":"AXWindow","name":"Inbox"},{"role":"AXGroup"}]`.
    ///
    /// Above `maxHops`, the middle of the chain is dropped: the `maxHops / 2` containers nearest the
    /// root and the rest nearest the element are kept. Names are trimmed, limited to 80 characters,
    /// and omitted when empty. Returns nil for an empty chain or `maxHops == 0`.
    public static func ancestorsJSON(leafFirst: [AncestorHop], maxHops: Int = maxAncestorHops) -> String? {
        guard !leafFirst.isEmpty, maxHops > 0 else { return nil }
        var chain = Array(leafFirst.reversed())
        if chain.count > maxHops {
            let head = maxHops / 2
            chain = Array(chain.prefix(head) + chain.suffix(maxHops - head))
        }
        let objects = chain.map { hop in
            var object = "{\"role\":\(ScreenpipeJSON.string(hop.role))"
            if let name = hop.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                let capped = String(String.UnicodeScalarView(name.unicodeScalars.prefix(maxAncestorNameLength)))
                object += ",\"name\":\(ScreenpipeJSON.string(capped))"
            }
            return object + "}"
        }
        return "[\(objects.joined(separator: ","))]"
    }
}
