import Foundation

/// `ui_events.event_type` values, named as in screenpipe.
public enum EventType: String, Sendable, CaseIterable {
    case click
    case text
    case scroll
    case appSwitch = "app_switch"
    case windowFocus = "window_focus"
}

/// The app and window an event is attributed to.
public struct EventContext: Sendable, Equatable {
    public var appName: String?
    public var appPID: Int32?
    public var windowTitle: String?
    public var browserURL: String?

    public init(appName: String? = nil, appPID: Int32? = nil, windowTitle: String? = nil, browserURL: String? = nil) {
        self.appName = appName
        self.appPID = appPID
        self.windowTitle = windowTitle
        self.browserURL = browserURL
    }

    /// Whether two contexts belong to the same (app, window) target. The URL is ignored:
    /// it can lag the title, and a tab change already changes the title.
    func isSameTarget(as other: EventContext) -> Bool {
        appName == other.appName && appPID == other.appPID && windowTitle == other.windowTitle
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

/// One semantic UI event, destined for a `ui_events` row.
public struct UIEvent: Sendable, Equatable {
    public static let maxTitleLength = 200

    public enum Kind: Sendable, Equatable {
        /// `button`: 0 left, 1 right, 2 middle.
        case click(x: Int, y: Int, button: Int, clickCount: Int, modifiers: Modifiers)
        case text(String)
        /// Start position of the gesture and summed deltas.
        case scroll(x: Int, y: Int, deltaX: Int, deltaY: Int)
        case appSwitch(appName: String)
        case windowFocus(title: String)
    }

    /// In-memory id linking this event to the capture trigger it causes; never stored.
    public let token: UUID
    public let stamp: EventStamp
    public let context: EventContext
    public let element: ElementContext?
    public let kind: Kind

    public init(
        token: UUID = UUID(),
        stamp: EventStamp,
        context: EventContext,
        element: ElementContext? = nil,
        kind: Kind
    ) {
        self.token = token
        self.stamp = stamp
        self.context = context
        self.element = element
        self.kind = kind
    }

    public var eventType: EventType {
        switch kind {
        case .click: .click
        case .text: .text
        case .scroll: .scroll
        case .appSwitch: .appSwitch
        case .windowFocus: .windowFocus
        }
    }

    /// `ui_events.text_content`: typed text, the new app's name, or the new window title.
    public var textContent: String? {
        switch kind {
        case .text(let text): text
        case .appSwitch(let appName): appName
        case .windowFocus(let title): title
        case .click, .scroll: nil
        }
    }

    /// `ui_events.text_length`: Unicode scalar count of a typed burst, as screenpipe's `chars().count()`.
    public var textLength: Int? {
        if case .text(let text) = kind { text.unicodeScalars.count } else { nil }
    }

    /// An `app_switch` event; the app name is stored in `text_content`.
    public static func appSwitch(appName: String, pid: Int32, stamp: EventStamp) -> UIEvent {
        UIEvent(
            stamp: stamp,
            context: EventContext(appName: appName, appPID: pid),
            kind: .appSwitch(appName: appName)
        )
    }

    /// A `window_focus` event; the title (≤200 characters) goes in both `text_content` and `window_title`.
    public static func windowFocus(title: String, context: EventContext, stamp: EventStamp) -> UIEvent {
        let title = title.truncated(to: maxTitleLength)
        var context = context
        context.windowTitle = title
        return UIEvent(stamp: stamp, context: context, kind: .windowFocus(title: title))
    }
}
