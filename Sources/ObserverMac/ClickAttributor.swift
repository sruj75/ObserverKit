import ApplicationServices
import Foundation
import ObserverCore
import os

/// A click attributed to the app, window and element under the pointer.
public struct AttributedClick: Sendable, Equatable {
    public var input: RawInput
    public var appName: String
    public var windowTitle: String
    public var element: ElementContext?
    /// The clicked browser window's page URL, for known browsers.
    public var browserURL: String?

    /// The clicked app and window, for `PrivacyPolicy.allowsClick`.
    public var privacyTarget: PrivacyTarget {
        PrivacyTarget(appName: appName, pid: input.targetPID, windowTitle: windowTitle)
    }
}

/// Resolves a mouse-down to the element under it, as screenpipe's `capture_click_at_position`
/// (`platform/macos.rs`). Runs on `AXQueue.shared`, never in the tap callback.
///
/// A click is dropped (nil) when, in order:
/// - it is older than 2 s, its target pid is unknown, it is in the top 30 points (menu bar), it
///   targets the observer, its app has no name, or the policy excludes the app;
/// - the hit-test fails (for a browser, the receiver window is tried instead), or the element
///   belongs to another process or to the observer;
/// - no `AXWindow` is found (the `AXWindow` attribute, else the `AXParent` chain);
/// - `allowsClick` rejects the clicked app and window title (`AXTitle`, else `AXDescription`):
///   a missing or blank title, or a private-browsing title.
///
/// Guarantee: every click it returns passes `allowsClick` for the clicked app and window, so
/// consumers need not check it again.
public final class ClickAttributor: Sendable {
    /// Screenpipe's `CLICK_ATTRIBUTION_MAX_AGE`.
    public static let maxAge: Duration = .seconds(2)
    /// Screenpipe's `validate_click_preflight` menu-bar band.
    public static let menuBarHeight = 30.0
    /// Screenpipe's `collect_ancestor_chain` time budget; the hop limit is `ElementContext.maxAncestorHops`.
    public static let ancestorBudget: Duration = .milliseconds(15)

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "click")

    private let policy: PrivacyPolicy
    /// The observer's pid, from the policy.
    private let ownPID: pid_t?

    public init(policy: PrivacyPolicy) {
        self.policy = policy
        self.ownPID = policy.ownPID
    }

    /// The age limit is checked before waiting for the AX queue, not after: screenpipe's
    /// `validate_click_request_age` runs before taking the lock, so waiting behind another query
    /// keeps the click instead of dropping it.
    public func attribute(_ input: RawInput) async -> AttributedClick? {
        guard ContinuousClock.now - input.uptime <= Self.maxAge else { return Self.drop("older than 2 s", input) }
        return await AXQueue.shared.run { [self] in resolve(input) }
    }

    private func resolve(_ input: RawInput) -> AttributedClick? {
        let pid = input.targetPID
        guard pid > 0, input.x.isFinite, input.y.isFinite else { return Self.drop("no target pid or point", input) }
        guard input.y >= Self.menuBarHeight else { return Self.drop("menu bar", input) }
        guard pid != ownPID else { return Self.drop("own app", input) }
        guard let appName = AppIdentity.name(pid: pid) else { return Self.drop("no app name", input) }
        guard policy.shouldCaptureApp(appName) else { return Self.drop("excluded app", input) }
        let isBrowser = BrowserURLRules.isKnownBrowser(appName)

        if isBrowser {
            // Firefox starts its full accessibility provider when AXRole is read on the app
            // (Mozilla bug 1845364).
            _ = AXElement.application(pid).withTimeout().role
        }

        let hit: AXElement
        let elementHit: Bool
        if let element = AXElement.systemWide.element(at: input.x, input.y) {
            (hit, elementHit) = (element, true)
        } else if isBrowser, let window = receiverWindow(of: input) {
            // Safari can report hit-testing as unsupported while exposing its windows.
            (hit, elementHit) = (window, false)
        } else {
            return Self.drop("hit-test failed", input)
        }
        guard isClickTarget(hit, pid: pid) else { return Self.drop("element belongs to pid \(hit.pid ?? -1)", input) }
        hit.withTimeout()

        guard let window = clickedWindow(of: hit, pid: pid) else { return Self.drop("no AXWindow above \(hit.role ?? "?")", input) }
        window.withTimeout()
        let rawTitle = Self.title(of: window)
        let target = PrivacyTarget(appName: appName, pid: pid, windowTitle: rawTitle)
        guard policy.allowsClick(target), let windowTitle = rawTitle else {
            return Self.drop(rawTitle?.isEmpty == false ? "private window title" : "no window title", input)
        }

        let element = elementHit ? context(of: hit, x: input.x, y: input.y) : nil
        var url: String?
        if isBrowser {
            url = BrowserURLReader.url(of: window)
            // A title change during the lookup means the URL may belong to the next page.
            if Self.title(of: window) != rawTitle { url = nil }
        }
        return AttributedClick(input: input, appName: appName, windowTitle: windowTitle, element: element, browserURL: url)
    }

    /// Logs why a click was dropped, at debug level, without the window title or element text.
    private static func drop(_ reason: String, _ input: RawInput) -> AttributedClick? {
        logger.debug("click dropped (pid \(input.targetPID)): \(reason, privacy: .public)")
        return nil
    }

    /// Screenpipe's `validate_click_element_pid`: the element belongs to the event's target and
    /// not to the observer.
    private func isClickTarget(_ element: AXElement, pid: pid_t) -> Bool {
        guard let elementPID = element.pid else { return false }
        return elementPID == pid && elementPID != ownPID
    }

    private static func title(of window: AXElement) -> String? {
        window.string(kAXTitleAttribute) ?? window.string(kAXDescriptionAttribute)
    }

    /// Screenpipe's `clicked_window_for_receiver`: the app window whose WindowServer id is the
    /// mouse-down's receiver window.
    private func receiverWindow(of input: RawInput) -> AXElement? {
        guard let wanted = input.receiverWindowID else { return nil }
        let app = AXElement.application(input.targetPID).withTimeout()
        return app.elements(kAXWindowsAttribute).first { window in
            window.withTimeout().windowID == wanted && isClickTarget(window, pid: input.targetPID)
        }
    }

    /// Screenpipe's `resolve_clicked_window`: `AXWindow`, else the `AXParent` chain up to an
    /// `AXWindow`, checking each hop's pid and stopping on a cycle.
    private func clickedWindow(of element: AXElement, pid: pid_t) -> AXElement? {
        if let window = element.element(kAXWindowAttribute) {
            return isClickTarget(window, pid: pid) ? window : nil
        }
        var seen: [AXElement] = []
        var current: AXElement? = element
        while let node = current, !seen.contains(node) {
            seen.append(node)
            node.withTimeout()
            guard isClickTarget(node, pid: pid) else { return nil }
            if node.role == kAXWindowRole { return node }
            current = node.parent
        }
        return nil
    }

    /// Screenpipe's `build_click_element_context`.
    private func context(of element: AXElement, x: Double, y: Double) -> ElementContext? {
        guard var role = element.role else { return nil }
        var bounds = element.bounds
        var name = AXRules.clickName(
            role: role,
            title: element.string(kAXTitleAttribute),
            description: element.string(kAXDescriptionAttribute),
            value: { element.string(kAXValueAttribute) },
            roleDescription: { element.string(kAXRoleDescriptionAttribute) })

        if name == nil, let match = AXTreeSearch.labeledDescendant(
            of: element, x: x, y: y,
            role: { $0.role },
            label: { AXRules.label(title: $0.string(kAXTitleAttribute), value: $0.string(kAXValueAttribute),
                                   description: $0.string(kAXDescriptionAttribute)) },
            bounds: { $0.withTimeout().bounds },
            children: \.children
        ) {
            role = match.role
            name = match.label
            bounds = match.bounds
        }

        if PrivacyPolicy.isPasswordField(role: role, name: name) {
            return .passwordField(role: role, bounds: bounds)
        }
        // The chain starts at the hit-test element; a labeled descendant sits below it.
        let ancestors = Self.ancestors(of: element)
        let value = AXRules.clickValueAllowed(role: role) ? element.string(kAXValueAttribute) : nil
        return ElementContext(
            role: role, name: name, value: value, description: element.string(kAXDescriptionAttribute),
            bounds: bounds, ancestors: ancestors)
    }

    /// Screenpipe's `collect_ancestor_chain`: `AXParent` hops nearest first, each with its role and
    /// title or description, stopping after the window, at 12 hops, or when 15 ms have passed.
    static func ancestors(of element: AXElement) -> [AncestorHop] {
        let start = ContinuousClock.now
        var chain: [AncestorHop] = []
        var current = element.parent
        while let node = current, chain.count < ElementContext.maxAncestorHops, ContinuousClock.now - start < ancestorBudget {
            node.withTimeout()
            guard let role = node.role else { break }
            chain.append(AncestorHop(role: role, name: node.string(kAXTitleAttribute) ?? node.string(kAXDescriptionAttribute)))
            if role == kAXWindowRole { break }
            current = node.parent
        }
        return chain
    }
}
