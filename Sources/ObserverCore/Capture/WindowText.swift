import Foundation

/// The focused window's identity and visible text.
package struct WindowText: Sendable, Equatable {
    package enum Truncation: Sendable, Equatable {
        case maxNodes
        case timeout
    }

    package var appName: String
    package var pid: Int32
    package var windowTitle: String?
    package var windowIdentifier: String?
    /// The window's frame in global points, for picking the display and cropping OCR.
    package var windowFrame: ScreenRect?
    package var browserURL: String?
    /// Each piece of text with the role it came from, for `TextQuality.isThin`.
    package var nodes: [TextNode]
    /// The text joined with "\n", at most 50,000 bytes.
    package var text: String
    package var truncation: Truncation?

    package init(
        appName: String, pid: Int32, windowTitle: String? = nil, windowIdentifier: String? = nil,
        windowFrame: ScreenRect? = nil, browserURL: String? = nil, nodes: [TextNode] = [], text: String = "",
        truncation: Truncation? = nil
    ) {
        self.appName = appName
        self.pid = pid
        self.windowTitle = windowTitle
        self.windowIdentifier = windowIdentifier
        self.windowFrame = windowFrame
        self.browserURL = browserURL
        self.nodes = nodes
        self.text = text
        self.truncation = truncation
    }

    package var privacyTarget: PrivacyTarget {
        PrivacyTarget(appName: appName, pid: pid, windowTitle: windowTitle, windowIdentifier: windowIdentifier)
    }
}

package enum WindowTextResult: Sendable, Equatable {
    case text(WindowText)
    /// The gate refused the window; nothing below it was read.
    case skipped(PrivacyTarget)
    /// The app has no window to read.
    case notFound
}
