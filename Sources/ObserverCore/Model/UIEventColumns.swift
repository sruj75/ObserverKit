import Foundation

extension UIEvent {
    /// The `ui_events` row for an event. `id` and `frame_id` are assigned by storage.
    package struct Columns: Sendable, Equatable {
        package var timestamp: Date
        package var sessionID: UUID
        package var relativeMs: Int64
        package var eventType: EventType
        package var x: Int?
        package var y: Int?
        package var deltaX: Int?
        package var deltaY: Int?
        package var button: Int?
        package var clickCount: Int?
        package var keyCode: Int?
        /// Modifier bits for clicks and keys; the operation's ASCII code for clipboard events.
        package var modifiers: Int?
        package var textContent: String?
        /// UTF-8 byte length of `textContent`.
        package var textLength: Int?
        package var appName: String?
        /// Set only for `app_switch`.
        package var appPID: Int?
        package var windowTitle: String?
        package var browserURL: String?
        package var elementRole: String?
        package var elementName: String?
        package var elementValue: String?
        package var elementDescription: String?
        package var elementBounds: String?
        package var elementAncestors: String?
    }

    package var columns: Columns {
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

    /// JSON for `element_bounds` and `element_ancestors`, with sorted keys. Bounds with a
    /// non-finite number can't be encoded and aren't stored.
    private static func json(_ value: some Encodable) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) }
    }
}
