import AppKit
import ApplicationServices
import CoreGraphics
import ObserverCore
import os

/// Something the observer reacts to.
package enum SystemEvent: Sendable, Equatable {
    /// Recording must stop (`true`) or may resume (`false`): screen lock, screensaver or sleep.
    case suspendedChanged(Bool)
    /// The screenshot stream must be rebuilt: after unlock, wake, or a display reconfiguration.
    case streamInvalidated(reason: String)
    case permissionsChanged(PermissionStatus)
}

/// Permissions, screen lock, screensaver, sleep, and display changes.
///
/// Lock tracking:
/// - `com.apple.screenIsLocked` / `screenIsUnlocked` distributed notifications.
/// - A 5 s `CGSessionCopyCurrentDictionary` poll as a safety net for missed notifications.
/// - `willSleep` counts as suspended.
/// - On wake, the lock is checked at once and again 5 s later, because the unlock notification can
///   be lost across sleep.
///
/// The screensaver also stops recording while it runs, even when it doesn't lock. Unlock, wake and
/// display reconfiguration (completion only, `CGDisplayRegisterReconfigurationCallback`) each emit
/// `streamInvalidated`.
///
/// Permission changes go through `PermissionReporter`: nothing is reported for 10 s after unlock,
/// wake or a display change, and a loss within 5 s of the previous loss is not reported again.
@MainActor
package final class SystemState {
    package let events: AsyncStream<SystemEvent>
    private let continuation: AsyncStream<SystemEvent>.Continuation

    package var permissions: PermissionStatus { reporter.reported }
    private var reporter: PermissionReporter
    package var isSuspended: Bool { locked || screensaverRunning || asleep }
    /// Called after every 3 s permission re-check, whether or not it changed anything, so the
    /// observer can refresh what changes without an event (the browser check, the relaunch flag).
    package var onPermissionCheck: (@MainActor () -> Void)?

    private var locked = false
    private var screensaverRunning = false
    private var asleep = false
    /// Whether the event tap could be created; nil before the first attempt.
    private var inputTapCreated: Bool?
    /// The last screen enumeration found no displays while preflight said granted.
    private var screenEnumerationEmpty = false
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var tasks: [Task<Void, Never>] = []
    private var displayCallbackRegistered = false
    /// Remembers which permissions were asked for, so a second request opens System Settings.
    private let defaults: UserDefaults

    /// Safety-net poll for missed lock notifications.
    package static let lockPollInterval: Duration = .seconds(5)
    package static let permissionPollInterval: Duration = .seconds(3)
    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "system-state")

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        (events, continuation) = AsyncStream.makeStream(of: SystemEvent.self)
        reporter = PermissionReporter(initial: Self.currentPermissions(inputTapCreated: nil, screenEnumerationEmpty: false))
        locked = Self.sessionIsLocked()
    }

    // MARK: Lifecycle

    package func start() {
        let distributed = DistributedNotificationCenter.default()
        observe(distributed, "com.apple.screenIsLocked") { $0.setLocked(true) }
        observe(distributed, "com.apple.screenIsUnlocked") { $0.setLocked(false) }
        observe(distributed, "com.apple.screensaver.didstart") { $0.setSuspended { $0.screensaverRunning = true } }
        observe(distributed, "com.apple.screensaver.didstop") { $0.setSuspended { $0.screensaverRunning = false } }

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification.rawValue) { $0.setSuspended { $0.asleep = true } }
        observe(workspace, NSWorkspace.didWakeNotification.rawValue) { $0.didWake() }

        registerDisplayCallback()

        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.lockPollInterval)
                self?.setLocked(Self.sessionIsLocked())
            }
        })
        tasks.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.permissionPollInterval)
                self?.refreshPermissions()
                self?.onPermissionCheck?()
            }
        })
    }

    package func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers.removeAll()
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        if displayCallbackRegistered {
            CGDisplayRemoveReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
            displayCallbackRegistered = false
        }
        continuation.finish()
    }

    // MARK: Permissions

    /// Records whether the event tap was created, which is trusted over
    /// `CGPreflightListenEventAccess`. No probe tap is created to check: one can inject ghost keys.
    package func reportInputTap(created: Bool) {
        inputTapCreated = created
        refreshPermissions()
    }

    /// Records whether the last ScreenCaptureKit enumeration found displays: none while preflight
    /// says granted means the grant isn't effective, so Screen Recording is reported lost (subject
    /// to the grace and loss cooldown) until an enumeration finds displays again.
    package func reportScreenEnumeration(displaysFound: Bool) {
        guard screenEnumerationEmpty == displaysFound else { return }
        screenEnumerationEmpty = !displaysFound
        refreshPermissions()
    }

    /// Screen Recording is granted, but ScreenCaptureKit still finds no displays: the grant takes
    /// effect only after the host process restarts.
    package var screenRecordingNeedsRelaunch: Bool {
        screenEnumerationEmpty && CGPreflightScreenCaptureAccess()
    }

    package func refreshPermissions() {
        let current = Self.currentPermissions(inputTapCreated: inputTapCreated, screenEnumerationEmpty: screenEnumerationEmpty)
        guard let next = reporter.update(current, now: .now) else { return }
        continuation.yield(.permissionsChanged(next))
    }

    /// Armed by unlock, wake and display changes.
    private func startPermissionGrace() {
        reporter.startGrace(now: .now)
    }

    private static func currentPermissions(inputTapCreated: Bool?, screenEnumerationEmpty: Bool) -> PermissionStatus {
        PermissionStatus(
            accessibility: AXIsProcessTrusted(),
            inputMonitoring: inputTapCreated == true || CGPreflightListenEventAccess(),
            screenRecording: CGPreflightScreenCaptureAccess() && !screenEnumerationEmpty)
    }

    /// Asks macOS for a permission the first time (its prompt), and opens the System Settings pane
    /// when it was already asked.
    package func request(_ permission: Permission) {
        let key = "askedPermission.\(permission.rawValue)"
        let asked = defaults.bool(forKey: key)
        defaults.set(true, forKey: key)
        guard !asked else {
            NSWorkspace.shared.open(permission.settingsURL)
            return
        }
        switch permission {
        case .accessibility:
            let prompt = "AXTrustedCheckOptionPrompt" as CFString  // kAXTrustedCheckOptionPrompt
            _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        case .inputMonitoring:
            _ = CGRequestListenEventAccess()
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
        }
    }

    // MARK: Lock, sleep, display

    private func setLocked(_ isLocked: Bool) {
        guard isLocked != locked else { return }
        setSuspended { $0.locked = isLocked }
        if !isLocked {
            startPermissionGrace()
            continuation.yield(.streamInvalidated(reason: "unlock"))
        }
    }

    private func setSuspended(_ change: (SystemState) -> Void) {
        let before = isSuspended
        change(self)
        if isSuspended != before {
            Self.logger.info("recording \(self.isSuspended ? "suspended" : "resumed", privacy: .public)")
            continuation.yield(.suspendedChanged(isSuspended))
        }
    }

    private func didWake() {
        setSuspended { $0.asleep = false }
        startPermissionGrace()
        continuation.yield(.streamInvalidated(reason: "wake"))
        setLocked(Self.sessionIsLocked())
        tasks.append(Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            self?.setLocked(Self.sessionIsLocked())
        })
    }

    fileprivate func displaysReconfigured() {
        startPermissionGrace()
        continuation.yield(.streamInvalidated(reason: "display"))
    }

    private func registerDisplayCallback() {
        let error = CGDisplayRegisterReconfigurationCallback(displayReconfigured, Unmanaged.passUnretained(self).toOpaque())
        displayCallbackRegistered = error == .success
        if !displayCallbackRegistered {
            Self.logger.error("CGDisplayRegisterReconfigurationCallback failed: \(error.rawValue)")
        }
    }

    /// The session dictionary's lock flag, which catches every lock method.
    nonisolated static func sessionIsLocked() -> Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
    }

    private func observe(_ center: NotificationCenter, _ name: String, _ handler: @escaping @MainActor (SystemState) -> Void) {
        let token = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self)
            }
        }
        observers.append((center, token))
    }
}

/// Registered from the main thread, so it is called there.
private func displayReconfigured(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags, _ userInfo: UnsafeMutableRawPointer?) {
    guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
    let state = Unmanaged<SystemState>.fromOpaque(userInfo).takeUnretainedValue()
    MainActor.assumeIsolated { state.displaysReconfigured() }
}
