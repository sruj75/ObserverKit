import ApplicationServices
import Foundation
import ObserverCore
import os

/// Turns on the full Accessibility tree of the focused app, as screenpipe's walker does
/// (`tree/macos.rs`, enhanced AX mode).
///
/// Chromium and Electron build their DOM tree only when asked. Each pid is asked once
/// (`EnhancedAccessibilityCache`); if either flag already reads true, nothing is written. While a
/// text input is focused (or focus is unknown) only `AXManualAccessibility` is set, because
/// `AXEnhancedUserInterface` advertises a screen reader and is the flag most likely to disturb
/// the input; otherwise both are set, since some apps answer only one of them. After a write the
/// renderer needs a moment, so the first walk waits 150 ms once.
enum EnhancedAccessibility {
    private static let cache = OSAllocatedUnfairLock(initialState: EnhancedAccessibilityCache())

    /// Screenpipe's one-time settle after enabling the mode.
    static let settle: TimeInterval = 0.15

    /// Call on the walk queue before walking `app`'s window.
    static func ensure(app: AXElement, pid: pid_t) {
        let now = ContinuousClock.now
        guard cache.withLock({ $0.shouldEnable(pid: pid, now: now) }) else { return }
        if app.bool(AXAttribute.enhancedUserInterface) == true || app.bool(AXAttribute.manualAccessibility) == true {
            return
        }
        let changed: Bool
        if focusIsEditable(app: app) == false {
            let eui = app.set(AXAttribute.enhancedUserInterface, true)
            let manual = app.set(AXAttribute.manualAccessibility, true)
            changed = eui || manual
        } else {
            changed = app.set(AXAttribute.manualAccessibility, true)
        }
        if changed { Thread.sleep(forTimeInterval: settle) }
    }

    /// Screenpipe's shutdown cleanup: leave the app's `AXManualAccessibility` off.
    static func disableManual(pid: pid_t) {
        AXElement.application(pid).withTimeout().set(AXAttribute.manualAccessibility, false)
    }

    /// Screenpipe's `focused_element_editability`: nil when nothing focused can be read.
    private static func focusIsEditable(app: AXElement) -> Bool? {
        guard let focused = app.element(kAXFocusedUIElementAttribute)
            ?? AXElement.systemWide.element(kAXFocusedUIElementAttribute)
        else { return nil }
        focused.withTimeout(AXElement.walkTimeout)
        if let role = focused.role, AXRules.isEditableRole(role) { return true }
        return focused.bool(AXAttribute.editable) ?? false
    }
}
