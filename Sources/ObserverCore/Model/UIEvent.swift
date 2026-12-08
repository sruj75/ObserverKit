import Foundation

/// `ui_events.event_type` values, named as in screenpipe.
public enum EventType: String, Sendable, CaseIterable {
    case click
    case move
    case scroll
    case key
    case text
    case appSwitch = "app_switch"
    case windowFocus = "window_focus"
    case clipboard
}

/// The app and window an event is attributed to.
///
/// Equality is screenpipe's "same target" test for typing and scroll bursts: app name and window title.
public struct EventContext: Sendable, Equatable {
    public var appName: String?
    public var windowTitle: String?

    public init(appName: String? = nil, windowTitle: String? = nil) {
        self.appName = appName
        self.windowTitle = windowTitle
    }
}

/// When an event happened: wall-clock time plus its place in the recording session.
public struct EventStamp: Sendable, Equatable {
    public var timestamp: Date
    public var sessionID: UUID
    /// Milliseconds since the session started.
    public var relativeMs: Int64

    public init(timestamp: Date, sessionID: UUID, relativeMs: Int64) {
        self.timestamp = timestamp
        self.sessionID = sessionID
        self.relativeMs = relativeMs
    }
}

/// One semantic UI event, destined for a `ui_events` row. Mirrors screenpipe's `UiEvent`;
/// `columns` maps it to the stored row.
public struct UIEvent: Sendable, Equatable {
    /// Byte limits screenpipe applies to window titles and clipboard text.
    public static let maxWindowTitleBytes = 200
    public static let maxClipboardBytes = 1000

    public enum Kind: Sendable, Equatable {
        /// `button`: 0 left, 1 right.
        case click(x: Int, y: Int, button: Int, clickCount: Int, modifiers: Modifiers)
        case move(x: Int, y: Int)
        /// Start position of the gesture and summed deltas.
        case scroll(x: Int, y: Int, deltaX: Int16, deltaY: Int16)
        case key(keyCode: UInt16, modifiers: Modifiers)
        case text(String)
        /// The new app's name is `context.appName`.
        case appSwitch(pid: Int32)
        /// The app and title are `context.appName` and `context.windowTitle`.
        case windowFocus
        case clipboard(ClipboardOperation, content: String?)
    }

    /// In-memory id linking this event to the capture trigger it causes (screenpipe's correlation id); never stored.
    public let token: UUID
    public let stamp: EventStamp
    public let context: EventContext
    /// URL of the clicked browser window. Screenpipe sets it only on clicks, so only `click(...)` takes one.
    public let browserURL: String?
    public let element: ElementContext?
    public let kind: Kind

    public init(
        token: UUID = UUID(),
        stamp: EventStamp,
        context: EventContext,
        element: ElementContext? = nil,
        kind: Kind
    ) {
        self.init(token: token, stamp: stamp, context: context, browserURL: nil, element: element, kind: kind)
    }

    private init(
        token: UUID = UUID(), stamp: EventStamp, context: EventContext,
        browserURL: String?, element: ElementContext?, kind: Kind
    ) {
        self.token = token
        self.stamp = stamp
        self.context = context
        self.browserURL = browserURL
        self.element = element
        self.kind = kind
    }

    public var eventType: EventType {
        switch kind {
        case .click: .click
        case .move: .move
        case .scroll: .scroll
        case .key: .key
        case .text: .text
        case .appSwitch: .appSwitch
        case .windowFocus: .windowFocus
        case .clipboard: .clipboard
        }
    }

    /// A click attributed to the clicked app and window; the title is truncated to 200 bytes.
    public static func click(
        x: Int, y: Int, button: Int, clickCount: Int, modifiers: Modifiers,
        appName: String, windowTitle: String, browserURL: String? = nil,
        element: ElementContext?, stamp: EventStamp
    ) -> UIEvent {
        UIEvent(
            stamp: stamp,
            context: EventContext(appName: appName, windowTitle: windowTitle.truncatedUTF8(maxBytes: maxWindowTitleBytes)),
            browserURL: browserURL,
            element: element,
            kind: .click(x: x, y: y, button: button, clickCount: clickCount, modifiers: modifiers)
        )
    }

    /// The frontmost app changed. Its name goes to `app_name` and `text_content`, its pid to `app_pid`;
    /// like screenpipe, the row has no window title. `element` is the focused element
    /// (built with `maxValueBytes: ElementContext.maxFocusedValueBytes`).
    public static func appSwitch(name: String, pid: Int32, element: ElementContext? = nil, stamp: EventStamp) -> UIEvent {
        UIEvent(stamp: stamp, context: EventContext(appName: name), element: element, kind: .appSwitch(pid: pid))
    }

    /// The app or its focused window title changed. The title is truncated to 200 bytes;
    /// `element` is the focused element (built with `maxValueBytes: ElementContext.maxFocusedValueBytes`).
    public static func windowFocus(app: String, title: String?, element: ElementContext? = nil, stamp: EventStamp) -> UIEvent {
        UIEvent(
            stamp: stamp,
            context: EventContext(appName: app, windowTitle: title?.truncatedUTF8(maxBytes: maxWindowTitleBytes)),
            element: element,
            kind: .windowFocus
        )
    }

    /// A clipboard operation. The content is truncated to 1000 bytes and then passed through
    /// `redact` (PII removal, `PIIRedactor.redact` by default), in screenpipe's order.
    public static func clipboard(
        _ operation: ClipboardOperation, content: String?, context: EventContext, stamp: EventStamp,
        redact: (String) -> String = PIIRedactor.redact
    ) -> UIEvent {
        let content = content.map { redact($0.truncatedUTF8(maxBytes: maxClipboardBytes)) }
        return UIEvent(stamp: stamp, context: context, kind: .clipboard(operation, content: content))
    }

    /// A typed-text event with `redact` (PII removal; pass `PIIRedactor.redact`) applied to its
    /// text, keeping its token. Screenpipe redacts a burst after it is flushed; other event kinds
    /// are returned unchanged.
    public func redactingText(_ redact: (String) -> String) -> UIEvent {
        guard case .text(let text) = kind else { return self }
        return UIEvent(token: token, stamp: stamp, context: context, browserURL: browserURL, element: element, kind: .text(redact(text)))
    }
}
