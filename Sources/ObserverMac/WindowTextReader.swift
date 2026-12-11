import ApplicationServices
import Foundation
import ObserverCore

/// The focused window's identity and visible text.
public struct WindowText: Sendable, Equatable {
    public enum Truncation: Sendable, Equatable {
        case maxNodes
        case timeout
    }

    public var appName: String
    public var pid: Int32
    public var windowTitle: String?
    public var windowIdentifier: String?
    /// The window's frame in global points, for picking the display and cropping OCR.
    public var windowFrame: ScreenRect?
    public var browserURL: String?
    /// Each piece of text with the role it came from, for `TextQuality.isThin`.
    public var nodes: [TextNode]
    /// The text joined with "\n", at most 50,000 bytes.
    public var text: String
    public var truncation: Truncation?

    public var privacyTarget: PrivacyTarget {
        PrivacyTarget(appName: appName, pid: pid, windowTitle: windowTitle, windowIdentifier: windowIdentifier)
    }
}

public enum WindowTextResult: Sendable, Equatable {
    case text(WindowText)
    /// The gate refused the window; nothing below it was read.
    case skipped(PrivacyTarget)
    /// The app has no window to read.
    case notFound
}

/// Walks the focused window's Accessibility tree, as screenpipe's `walk_focused_window`
/// (`tree/macos.rs`), on `AXQueue.walk`. Screenpipe's walker doesn't take the click and focus
/// query lock, so a walk never holds up click attribution.
///
/// Order, as screenpipe's:
/// 1. An app the policy excludes is skipped before anything is written to it.
/// 2. The app's full tree is enabled once (`EnhancedAccessibility`).
/// 3. The window is found (`AXFocusedWindow`, `AXMainWindow`, then the first window-role entry of
///    `AXWindows` or the app's children), and its title and `AXIdentifier` are read.
/// 4. The caller's privacy gate decides; only then is the tree walked.
///
/// The walk is depth-first within 35 levels (40 for VS Code-like apps, `VSCodeRules`), 5000 nodes
/// and 250 ms, resetting the depth inside an `AXWebArea`, and yielding the thread every 100 nodes
/// so tight AX IPC doesn't starve input delivery. Skipped roles (including `AXSecureTextField`)
/// are not entered. Text roles contribute a node; `AXGroup` and `AXWebArea` values are appended
/// without one. The browser URL is read afterwards, for known browsers only.
///
/// Guarantee: no element below the window is read unless the gate allowed it, and an excluded app
/// is never touched at all.
public final class WindowTextReader: Sendable {
    public static let maxDepth = 35
    public static let maxNodes = 5000
    public static let walkTimeout: Duration = .milliseconds(250)
    /// Screenpipe yields the walker thread every 100 nodes.
    static let yieldInterval = 100

    private static let nodeAttributes = [kAXRoleAttribute, kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute]

    private let policy: PrivacyPolicy

    public init(policy: PrivacyPolicy) {
        self.policy = policy
    }

    /// `gate` runs on the walk queue with the window's identity; return false to skip the walk
    /// (for example `PrivacyPolicy.allowsFrame`, which may ask `BrowserPrivacyProbe`). The click
    /// and focus reads don't use this queue, so a slow gate delays only walks.
    public func read(pid: Int32, appName: String, gate: @escaping @Sendable (PrivacyTarget) -> Bool) async -> WindowTextResult {
        await AXQueue.walk.run { [policy] in Self.read(pid: pid, appName: appName, policy: policy, gate: gate) }
    }

    static func read(pid: Int32, appName: String, policy: PrivacyPolicy, gate: (PrivacyTarget) -> Bool) -> WindowTextResult {
        // Screenpipe returns `ExcludedApp` before enabling enhanced mode, so an excluded app (a
        // password manager) is never switched into it.
        guard policy.shouldCaptureApp(appName) else {
            return .skipped(PrivacyTarget(appName: appName, pid: pid))
        }
        let app = AXElement.application(pid).withTimeout(AXElement.walkTimeout)
        let walked = !AXRules.isUnwalkedApp(appName)
        if walked {
            EnhancedAccessibility.ensure(app: app, pid: pid)
        }
        guard let window = focusedWindow(of: app)?.withTimeout(AXElement.walkTimeout) else { return .notFound }

        var result = WindowText(
            appName: appName, pid: pid,
            windowTitle: window.string(kAXTitleAttribute),
            windowIdentifier: window.string(AXAttribute.identifier),
            windowFrame: window.frame.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil },
            nodes: [], text: "")
        guard gate(result.privacyTarget) else { return .skipped(result.privacyTarget) }
        guard walked else { return .text(result) }

        var walk = Walk(start: .now)
        // Screenpipe matches on the process name; a rebranded display name ("Grok Build" for
        // Cursor) would otherwise lose the terminal handling.
        if VSCodeRules.isVSCodeLike(appName) || AppIdentity.processName(pid: pid).map(VSCodeRules.isVSCodeLike) == true {
            walk.maxDepth = max(walk.maxDepth, VSCodeRules.maxDepth)
            // The window title keeps naming the last editor file while the terminal is focused.
            if let name = terminalWindowName(app: app) {
                result.windowTitle = name
                walk.vsCode = .terminal
            } else {
                walk.vsCode = .editor
            }
        }
        walk.visit(window, depth: 0)
        result.nodes = walk.nodes
        result.text = AXRules.cutUTF8(walk.text, maxBytes: AXRules.maxWalkTextBytes)
        result.truncation = walk.truncation
        if BrowserURLRules.isKnownBrowser(appName) {
            result.browserURL = BrowserURLReader.url(of: window)
        }
        return .text(result)
    }

    /// Screenpipe's `vscode_terminal_window_name`, from the app's focused element.
    static func terminalWindowName(app: AXElement) -> String? {
        guard let focused = app.element(kAXFocusedUIElementAttribute) else { return nil }
        return VSCodeRules.terminalWindowName(
            focused: focused,
            role: { $0.withTimeout(AXElement.walkTimeout).role },
            parent: { $0.parent },
            description: { $0.string(kAXDescriptionAttribute) },
            title: { $0.string(kAXTitleAttribute) })
    }

    /// Screenpipe's `resolve_focused_window`.
    static func focusedWindow(of app: AXElement) -> AXElement? {
        if let window = app.element(kAXFocusedWindowAttribute) ?? app.element(kAXMainWindowAttribute) {
            return window
        }
        if let window = app.elements(kAXWindowsAttribute).first(where: { AXRules.isWindowRole($0.role) }) {
            return window
        }
        return app.children.first { AXRules.isWindowRole($0.role) }
    }

    /// Screenpipe's `VsCodeMode`.
    enum VSCodeMode {
        /// The terminal is focused: only text inside the terminal's row list is kept.
        case terminal
        /// Anything else is focused: the terminal's row list is not entered.
        case editor
    }

    private struct Walk {
        let start: ContinuousClock.Instant
        var maxDepth = WindowTextReader.maxDepth
        /// Set for VS Code-like apps (screenpipe's `AppState::VsCode`).
        var vsCode: VSCodeMode?
        var insideWebArea = false
        var inTerminalList = false
        var nodeCount = 0
        var nodes: [TextNode] = []
        var text = ""
        var truncation: WindowText.Truncation?

        /// Screenpipe's `WalkState::should_stop`: the node cap first, then the time budget.
        mutating func shouldStop() -> Bool {
            if truncation != nil { return true }
            if nodeCount >= WindowTextReader.maxNodes {
                truncation = .maxNodes
            } else if ContinuousClock.now - start >= WindowTextReader.walkTimeout {
                truncation = .timeout
            }
            return truncation != nil
        }

        mutating func visit(_ element: AXElement, depth: Int) {
            guard !shouldStop(), depth < maxDepth else { return }
            nodeCount += 1
            if nodeCount.isMultiple(of: WindowTextReader.yieldInterval) {
                sched_yield()
            }
            element.withTimeout(AXElement.walkTimeout)
            // One round trip for role, value, title and description; a failed read skips the subtree.
            guard let values = element.batch(WindowTextReader.nodeAttributes),
                  let role = AXElement.string(from: values[0])
            else { return }
            if AXRules.skippedRoles.contains(role) { return }

            if vsCode != nil, role == "AXWebArea" { insideWebArea = true }
            let isTerminalList = vsCode != nil
                && VSCodeRules.isTerminalList(role: role, depth: depth, insideWebArea: insideWebArea)
            if isTerminalList, vsCode == .editor { return }

            let value = AXElement.string(from: values[1])
            if AXRules.textRoles.contains(role) {
                // With the VS Code terminal focused, text roles outside its rows are not kept.
                if vsCode != .terminal || inTerminalList, let nodeText = AXRules.nodeText(
                    role: role, value: value,
                    title: AXElement.string(from: values[2]), description: AXElement.string(from: values[3])) {
                    AXRules.appendText(nodeText, to: &text)
                    nodes.append(TextNode(role: role, text: nodeText))
                }
            } else if AXRules.valueContainerRoles.contains(role), let value, !value.isEmpty {
                AXRules.appendText(value, to: &text)
            }

            visitChildren(of: element, role: role, depth: depth, isTerminalList: isTerminalList)
        }

        private mutating func visitChildren(of element: AXElement, role: String, depth: Int, isTerminalList: Bool) {
            guard !shouldStop() else { return }
            // Electron and Chromium apps nest their content below many shell levels; the web area
            // gets the full depth budget.
            let next = role == "AXWebArea" ? 0 : depth + 1
            let wasInTerminalList = inTerminalList
            if isTerminalList { inTerminalList = true }
            defer { inTerminalList = wasInTerminalList }
            for child in element.children {
                if shouldStop() { break }
                visit(child, depth: next)
            }
        }
    }
}
