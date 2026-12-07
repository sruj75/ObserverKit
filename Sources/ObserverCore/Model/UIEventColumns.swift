import Foundation

extension UIEvent {
    /// The `ui_events` row for an event: a port of screenpipe's `UiEvent::to_db_insert` and the
    /// `text_length` it computes on insert. `id` and `frame_id` are assigned by storage.
    public struct Columns: Sendable, Equatable {
        public var timestamp: Date
        public var sessionID: UUID
        public var relativeMs: Int64
        public var eventType: EventType
        public var x: Int?
        public var y: Int?
        public var deltaX: Int?
        public var deltaY: Int?
        public var button: Int?
        public var clickCount: Int?
        public var keyCode: Int?
        /// Modifier bits for clicks and keys; the operation's ASCII code for clipboard events.
        public var modifiers: Int?
        public var textContent: String?
        /// UTF-8 byte length of `textContent` (Rust's `String::len`).
        public var textLength: Int?
        public var appName: String?
        /// Set only for `app_switch`.
        public var appPID: Int?
        public var windowTitle: String?
        public var browserURL: String?
        public var elementRole: String?
        public var elementName: String?
        public var elementValue: String?
        public var elementDescription: String?
        public var elementBounds: String?
        public var elementAncestors: String?
    }

    public var columns: Columns {
        var row = Columns(
            timestamp: stamp.timestamp,
            sessionID: stamp.sessionID,
            relativeMs: stamp.relativeMs,
            eventType: eventType,
            appName: context.appName,
            windowTitle: context.windowTitle,
            browserURL: browserURL,
            elementRole: element?.role,
            elementName: element?.name,
            elementValue: element?.value,
            elementDescription: element?.description,
            elementBounds: element?.bounds.flatMap { Self.json($0) },
            elementAncestors: element.flatMap { $0.ancestors.isEmpty ? nil : Self.json($0.ancestors) }
        )
        switch kind {
        case let .click(x, y, button, clickCount, modifiers):
            (row.x, row.y, row.button, row.clickCount) = (x, y, button, clickCount)
            row.modifiers = Int(modifiers.rawValue)
        case let .move(x, y):
            (row.x, row.y) = (x, y)
        case let .scroll(x, y, deltaX, deltaY):
            (row.x, row.y, row.deltaX, row.deltaY) = (x, y, Int(deltaX), Int(deltaY))
        case let .key(keyCode, modifiers):
            row.keyCode = Int(keyCode)
            row.modifiers = Int(modifiers.rawValue)
        case let .text(content):
            row.textContent = content
        case let .appSwitch(pid):
            row.textContent = context.appName
            row.appPID = Int(pid)
        case .windowFocus:
            row.textContent = context.windowTitle ?? context.appName
        case let .clipboard(operation, content):
            row.modifiers = Int(operation.asciiCode)
            row.textContent = content
        }
        row.textLength = row.textContent?.utf8.count
        return row
    }

    /// JSON for `element_bounds` and `element_ancestors`. Equal to screenpipe's as JSON values, not
    /// byte for byte: keys are sorted and whole numbers are written without `.0`. Bounds with a
    /// non-finite number cannot be encoded and are not stored.
    private static func json(_ value: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }
}
