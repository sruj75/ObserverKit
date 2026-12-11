import AppKit
import ApplicationServices
import CoreGraphics
import os

/// The macOS permissions the observer uses.
public enum Permission: String, Sendable, CaseIterable {
    case accessibility
    case inputMonitoring
    case screenRecording

    /// The Privacy & Security pane in System Settings.
    public var settingsURL: URL {
        let pane = switch self {
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        case .screenRecording: "Privacy_ScreenCapture"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!
    }

    /// The Automation pane, for the browser private-window check.
    public static let automationSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!
}

public struct PermissionStatus: Sendable, Equatable {
    public var accessibility: Bool
    public var inputMonitoring: Bool
    public var screenRecording: Bool

    public subscript(permission: Permission) -> Bool {
        get {
            switch permission {
            case .accessibility: accessibility
            case .inputMonitoring: inputMonitoring
            case .screenRecording: screenRecording
            }
        }
        set {
            switch permission {
            case .accessibility: accessibility = newValue
            case .inputMonitoring: inputMonitoring = newValue
            case .screenRecording: screenRecording = newValue
            }
        }
    }
}

/// Something the rest of the app reacts to.
public enum SystemEvent: Sendable, Equatable {
    /// Recording must stop (`true`) or may resume (`false`): screen lock, screensaver or sleep.
    case suspendedChanged(Bool)
    /// The screenshot stream must be rebuilt: after unlock, wake, or a display reconfiguration.
    case streamInvalidated(reason: String)
    case permissionsChanged(PermissionStatus)
}

/// Permissions, screen lock, screensaver, sleep, and display changes.
///
/// Lock tracking is screenpipe's `sleep_monitor`:
/// - `com.apple.screenIsLocked` / `screenIsUnlocked` distributed notifications.
/// - A 5 s `CGSessionCopyCurrentDictionary` poll as a safety net for missed notifications.
/// - `willSleep` counts as suspended.
/// - On wake, the lock is checked at once and again 5 s later, because the unlock notification
///   can be lost across sleep.
///
/// The screensaver notifications are our addition: the capture-privacy spec stops recording
/// while it runs, even when it doesn't lock. Unlock, wake and display reconfiguration (completion
/// only, `CGDisplayRegisterReconfigurationCallback`) each emit `streamInvalidated`.
///
/// Permission changes follow screenpipe's `permission_monitor`:
/// - For 10 s after unlock, wake or a display change, changes are not reported. Preflight checks
///   briefly read "denied" while TCC catches up and the capture stream is rebuilt, which was the
///   main cause of false permission-loss reports. A real change is reported by the first poll
///   after the grace.
/// - A permission lost within 5 s of its previous loss is not reported again, so toggling it in
///   System Settings doesn't flap; a restore is always reported.
@MainActor
public final class SystemState {
    public let events: AsyncStream<SystemEvent>
    private let continuation: AsyncStream<SystemEvent>.Continuation

    public private(set) var permissions: PermissionStatus
    public var isSuspended: Bool { locked || screensaverRunning || asleep }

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

    /// Screenpipe's CGSession safety-net poll interval.
    public static let lockPollInterval: Duration = .seconds(5)
    /// How often permissions are re-checked (design §9).
    public static let permissionPollInterval: Duration = .seconds(3)
    /// Screenpipe's `WAKE_GRACE`.
    public static let permissionGrace: Duration = .seconds(10)
    /// Screenpipe's `EMIT_COOLDOWN`, for losses.
    public static let permissionLossCooldown: Duration = .seconds(5)

    private var permissionGraceUntil: ContinuousClock.Instant?
    private var lastLoss: [Permission: ContinuousClock.Instant] = [:]

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "system-state")

    public init() {
        (events, continuation) = AsyncStream.makeStream(of: SystemEvent.self)
        permissions = PermissionStatus(accessibility: false, inputMonitoring: false, screenRecording: false)
        permissions = currentPermissions()
        locked = Self.sessionIsLocked()
    }

    // MARK: Lifecycle

    public func start() {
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
            }
        })
    }

    public func stop() {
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

    /// Records whether the event tap was created, which screenpipe trusts over
    /// `CGPreflightListenEventAccess` (it never creates a probe tap, which can inject ghost keys).
    public func reportInputTap(created: Bool) {
        inputTapCreated = created
        refreshPermissions()
    }

    /// Records whether the last ScreenCaptureKit enumeration found displays, as screenpipe's
    /// `report_screen_enumeration`: none while preflight says granted means the grant isn't
    /// effective, so Screen Recording is reported lost (subject to the grace and loss cooldown)
    /// until an enumeration finds displays again.
    public func reportScreenEnumeration(displaysFound: Bool) {
        guard screenEnumerationEmpty == displaysFound else { return }
        screenEnumerationEmpty = !displaysFound
        refreshPermissions()
    }

    public func refreshPermissions() {
        let now = ContinuousClock.now
        if let until = permissionGraceUntil, now < until { return }
        let current = currentPermissions()
        var next = permissions
        for permission in Permission.allCases where current[permission] != permissions[permission] {
            let lost = !current[permission]
            if lost, let previous = lastLoss[permission], now - previous < Self.permissionLossCooldown {
                continue
            }
            next[permission] = current[permission]
            if lost { lastLoss[permission] = now }
        }
        guard next != permissions else { return }
        permissions = next
        continuation.yield(.permissionsChanged(next))
    }

    /// Screenpipe's `notify_wake`, armed by unlock, wake and display changes.
    private func startPermissionGrace() {
        permissionGraceUntil = .now + Self.permissionGrace
    }

    private func currentPermissions() -> PermissionStatus {
        PermissionStatus(
            accessibility: AXIsProcessTrusted(),
            inputMonitoring: inputTapCreated == true || CGPreflightListenEventAccess(),
            screenRecording: CGPreflightScreenCaptureAccess() && !screenEnumerationEmpty)
    }

    /// Asks macOS for a permission the first time (its prompt), and opens the System Settings pane
    /// when it was already asked.
    public func request(_ permission: Permission) {
        let key = "askedPermission.\(permission.rawValue)"
        let asked = UserDefaults.standard.bool(forKey: key)
        UserDefaults.standard.set(true, forKey: key)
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

    /// Screenpipe's `check_screen_locked_cgsession`: catches every lock method.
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
