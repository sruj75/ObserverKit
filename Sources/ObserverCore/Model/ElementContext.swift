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

    /// `{"x":10,"y":30,"width":100,"height":20}`: keys in this fixed order, integral values without `.0`.
    ///
    /// Built by hand because `JSONEncoder` can only fix key order alphabetically.
    public var jsonString: String {
        let fields = [("x", x), ("y", y), ("width", width), ("height", height)]
        let body = fields.map { "\"\($0.0)\":\(Self.format($0.1))" }.joined(separator: ",")
        return "{\(body)}"
    }

    public init?(jsonString: String) {
        guard let decoded = try? JSONDecoder().decode(Self.self, from: Data(jsonString.utf8)) else {
            return nil
        }
        self = decoded
    }

    private static func format(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        if value.rounded() == value, abs(value) < 1e15 {
            return String(Int64(value))
        }
        return String(value)
    }
}

/// The Accessibility element a click landed on.
///
/// Name and description are truncated to 200 characters and value to 500, per the click-naming spec.
public struct ElementContext: Sendable, Equatable {
    public static let maxNameLength = 200
    public static let maxValueLength = 500

    public let role: String
    public let name: String?
    public let value: String?
    public let description: String?
    public let bounds: ElementBounds?

    public init(
        role: String,
        name: String? = nil,
        value: String? = nil,
        description: String? = nil,
        bounds: ElementBounds? = nil
    ) {
        self.role = role
        self.name = name?.truncated(to: Self.maxNameLength)
        self.value = value?.truncated(to: Self.maxValueLength)
        self.description = description?.truncated(to: Self.maxNameLength)
        self.bounds = bounds
    }
}

extension String {
    /// The first `maxLength` characters (grapheme clusters) of the string.
    func truncated(to maxLength: Int) -> String {
        count > maxLength ? String(prefix(maxLength)) : self
    }
}
