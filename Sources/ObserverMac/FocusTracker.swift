import AppKit
import ApplicationServices
import ObserverCore
import os

/// A focus event for the Recorder to stamp and store.
public enum FocusChange: Sendable, Equatable {
    case appSwitch(name: String, pid: Int32, element: ElementContext?, timestamp: Date)
    case windowFocus(app: String, title: String?, element: ElementContext?, timestamp: Date)
}

/// Tracks the focused app and its focused window, as screenpipe's `run_app_observer` and
/// `emit_focus_state` (`platform/macos.rs`).
///
/// - NSWorkspace activation, space change, unhide, wake and session activation ask for a refresh.
/// - The focused app is the system-wide `AXFocusedApplication` (`focusedAppPID`); without
///   Accessibility it is NSWorkspace's frontmost app.
/// - With Accessibility, an `AXObserver` on the focused app reports app (de)activation,
///   focused-window, focused-element and title changes. It is re-attached when the focused pid
///   changes, and removed before re-attaching and on `stop()`: leaked observers make Chromium
///   apps replay buffered keystrokes.
/// - Each refresh publishes a `FocusSnapshot`. For an app the policy allows, it emits `appSwitch`
///   when the app changed and `windowFocus` when the app or the window title changed, with the
///   focused element's context. The title of an excluded app is never read.
/// - Without Accessibility, only `appSwitch` is emitted (the partial-permission rule).
///
/// Difference from screenpipe: the last app and title are updated for excluded apps too, so
/// returning from an excluded app emits `appSwitch` as the spec requires ("each time the
/// frontmost application changes"); screenpipe keeps the last allowed app and stays silent.
///
/// Guarantee: `changes` holds only apps that pass `allowsFocusEvents`. `current` describes every
/// app, excluded ones included (without their window title), for consumers that check it themselves.
@MainActor
public final class FocusTracker {
    public let changes: AsyncStream<FocusChange>
    private let continuation: AsyncStream<FocusChange>.Continuation
    private let policy: PrivacyPolicy
    private let snapshot = OSAllocatedUnfairLock(initialState: FocusSnapshot.none)

    private var workspaceObservers: [NSObjectProtocol] = []
    private var observer: AXObserver?
    private var observedApp: AXElement?
    private var observedPID: pid_t?

    private var lastApp: String?
    private var lastPID: pid_t?
    private var lastTitle: String?

    private var refreshRunning = false
    private var refreshAgain = false
    private var pendingHint: AXElement?
    private var stopped = false

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "focus")

    /// Screenpipe's `observed_ax_notifications`. Value, selected-text and layout changes are left
    /// out: they fire per keystroke or per frame.
    static let notifications = [
        kAXApplicationActivatedNotification, kAXApplicationDeactivatedNotification,
        kAXFocusedWindowChangedNotification, kAXFocusedUIElementChangedNotification,
        kAXTitleChangedNotification,
    ]

    public init(policy: PrivacyPolicy) {
        self.policy = policy
        (changes, continuation) = AsyncStream.makeStream(of: FocusChange.self)
    }

    /// The latest snapshot; readable from any thread.
    public nonisolated var current: FocusSnapshot {
        snapshot.withLock { $0 }
    }

    public func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification,
        ] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleRefresh(hint: nil) }
            })
        }
        scheduleRefresh(hint: nil)
    }

    /// Removes every observer and leaves the observed app's `AXManualAccessibility` off, as
    /// screenpipe's shutdown does, then ends `changes`.
    public func stop() {
        stopped = true
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach(center.removeObserver)
        workspaceObservers.removeAll()
        if let pid = observedPID {
            EnhancedAccessibility.disableManual(pid: pid)
        }
        detach()
        // Let the run loop deliver anything the removal left pending.
        for _ in 0..<3 { CFRunLoopRunInMode(.defaultMode, 0.05, true) }
        continuation.finish()
    }

    /// Call when Accessibility is granted after start, so the observer attaches.
    public func accessibilityChanged() {
        scheduleRefresh(hint: nil)
    }

    // MARK: Refresh

    fileprivate func scheduleRefresh(hint: AXElement?) {
        guard !stopped else { return }
        if let hint { pendingHint = hint }
        if refreshRunning {
            refreshAgain = true
            return
        }
        refreshRunning = true
        Task {
            repeat {
                guard !stopped else { break }
                refreshAgain = false
                let hint = pendingHint
                pendingHint = nil
                await refresh(hint: hint)
            } while refreshAgain
            refreshRunning = false
        }
    }

    private func refresh(hint: AXElement?) async {
        let timestamp = Date()
        let trusted = AXIsProcessTrusted()
        let pid = await Self.focusedAppPID(trusted: trusted)
        let name = pid.flatMap(AppIdentity.name)
        // A focused-element hint from the previous app must not describe the new one.
        let hint = hint.flatMap { $0.pid == pid ? $0 : nil }

        if trusted, let pid, pid != observedPID {
            attach(pid: pid)
        }

        let allowed = policy.shouldCaptureApp(name)
        let (title, identifier): (String?, String?) = if allowed, trusted, let pid {
            await Self.focusedWindowIdentity(pid: pid)
        } else {
            (nil, nil)
        }
        snapshot.withLock {
            $0 = FocusSnapshot(generation: $0.generation + 1, pid: pid, appName: name,
                               windowTitle: title, windowIdentifier: identifier)
        }

        let appChanged = name != lastApp || pid != lastPID
        let titleChanged = title != lastTitle
        lastApp = name
        lastPID = pid
        lastTitle = title
        guard allowed, let name, let pid else { return }

        if appChanged {
            let element = trusted ? await Self.focusedElement(hint: hint) : nil
            continuation.yield(.appSwitch(name: name, pid: pid, element: element, timestamp: timestamp))
        }
        if trusted, appChanged || titleChanged {
            let element = await Self.focusedElement(hint: hint)
            continuation.yield(.windowFocus(app: name, title: title, element: element, timestamp: timestamp))
        }
    }

    /// Screenpipe's `get_focused_app_info`: the system-wide `AXFocusedApplication`, which names the
    /// app that has keyboard focus, including non-activating panels such as Spotlight, and doesn't
    /// lag behind AX notifications. NSWorkspace's frontmost app without Accessibility, or when AX
    /// doesn't answer.
    nonisolated static func focusedAppPID(trusted: Bool) async -> pid_t? {
        if trusted {
            let pid = await withCheckedContinuation { (continuation: CheckedContinuation<pid_t?, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    let app = AXElement.systemWide.withTimeout().element(kAXFocusedApplicationAttribute)
                    continuation.resume(returning: app?.pid)
                }
            }
            if let pid, pid > 0 { return pid }
        }
        return await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    }

    /// The focused window's `AXTitle` and `AXIdentifier` (screenpipe's `get_focused_window_title`,
    /// 0.1 s cap). Read off the AX queues, as screenpipe reads it without its query lock, so a
    /// click being attributed can't delay focus events.
    nonisolated static func focusedWindowIdentity(pid: pid_t) async -> (String?, String?) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let app = AXElement.application(pid).withTimeout()
                guard let window = app.element(kAXFocusedWindowAttribute)?.withTimeout() else {
                    continuation.resume(returning: (nil, nil))
                    return
                }
                continuation.resume(returning: (window.string(kAXTitleAttribute), window.string(AXAttribute.identifier)))
            }
        }
    }

    /// The focused element's context, skipped when another AX query is running.
    nonisolated static func focusedElement(hint: AXElement?) async -> ElementContext? {
        await AXQueue.shared.tryRun { FocusedElementReader.context(hint: hint) } ?? nil
    }

    // MARK: AXObserver

    private func attach(pid: pid_t) {
        detach()
        // A refresh queued before `stop()` must not attach a new observer after it.
        guard !stopped else { return }
        var created: AXObserver?
        guard AXObserverCreateWithInfoCallback(pid, observerCallback, &created) == .success, let created else {
            retryAttach(pid: pid)
            return
        }
        let app = AXElement.application(pid).withTimeout()
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let added = Self.notifications.filter {
            AXObserverAddNotification(created, app.ref, $0 as CFString, refcon) == .success
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .defaultMode)
        observer = created
        observedApp = app
        observedPID = pid
        if added.isEmpty {
            // The app isn't answering yet (still launching); screenpipe retries after 1 s.
            retryAttach(pid: pid)
        }
    }

    private func retryAttach(pid: pid_t) {
        Task {
            try? await Task.sleep(for: .seconds(1))
            // Not if focus has moved on to another app, which attached its own observer.
            guard !stopped, observedPID == nil || observedPID == pid else { return }
            observedPID = nil
            scheduleRefresh(hint: nil)
        }
    }

    private func detach() {
        guard let observer, let app = observedApp else {
            observedPID = nil
            return
        }
        for notification in Self.notifications {
            AXObserverRemoveNotification(observer, app.ref, notification as CFString)
        }
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopSourceInvalidate(source)
        CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        self.observer = nil
        observedApp = nil
        observedPID = nil
    }

    fileprivate func notified(_ notification: String, element: AXElement) {
        scheduleRefresh(hint: notification == kAXFocusedUIElementChangedNotification ? element : nil)
    }
}

/// Runs on the main run loop, where the observer source was added.
private func observerCallback(
    _ observer: AXObserver, _ element: AXUIElement, _ notification: CFString,
    _ info: CFDictionary, _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let tracker = Unmanaged<FocusTracker>.fromOpaque(refcon).takeUnretainedValue()
    let name = notification as String
    let element = AXElement(element)
    MainActor.assumeIsolated { tracker.notified(name, element: element) }
}

/// The focused element's context for `app_switch` and `window_focus` rows (screenpipe's
/// `build_element_context`): role, name, bounds, and a value only for text inputs (1000 bytes,
/// then PII-redacted). No description or ancestors. A password field keeps role and bounds only.
enum FocusedElementReader {
    static func context(hint: AXElement?) -> ElementContext? {
        guard let element = (hint ?? AXElement.systemWide.element(kAXFocusedUIElementAttribute))?.withTimeout(),
              let role = element.role
        else { return nil }
        let bounds = element.bounds
        let name = AXRules.focusName(
            title: element.string(kAXTitleAttribute),
            description: element.string(kAXDescriptionAttribute),
            roleDescription: { element.string(kAXRoleDescriptionAttribute) })
        if PrivacyPolicy.isPasswordField(role: role, name: name) {
            return .passwordField(role: role, bounds: bounds)
        }
        let value = AXRules.focusValueAllowed(role: role) ? element.string(kAXValueAttribute) : nil
        return ElementContext(role: role, name: name, value: value, bounds: bounds,
                              maxValueBytes: ElementContext.maxFocusedValueBytes)
    }
}
