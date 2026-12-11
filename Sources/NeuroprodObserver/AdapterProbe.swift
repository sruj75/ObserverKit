import AppKit
import ObserverCore
import ObserverMac

/// Manual checks for single macOS adapters (tasks.md §6): `NeuroprodObserver --probe <mode>`.
/// Each mode starts one adapter and logs what it sees. Capture and clipboard are exercised by the
/// pipeline itself (run without arguments), so they have no probe of their own.
@MainActor
enum AdapterProbe {
    static let modes = ["system", "input", "focus", "click", "text", "browser"]
    nonisolated static let policy = PrivacyPolicy()
    /// Keeps the adapters alive while the run loop runs.
    static var retained: [AnyObject] = []

    static func run(_ mode: String, arguments: [String]) {
        log("probe \(mode) (Ctrl+C to stop)")
        switch mode {
        case "system": system()
        case "input": input()
        case "focus": focus()
        case "click": click()
        case "text": Task { await text(delay: arguments.first.flatMap(Double.init) ?? 3) }
        case "browser": Task { await browser(request: arguments.contains("--request")) }
        default:
            log("unknown mode; use one of: \(modes.joined(separator: ", "))")
            exit(2)
        }
    }

    static func log(_ message: String) {
        let time = Date().formatted(.dateTime.hour().minute().second().secondFraction(.fractional(3)))
        print("[\(time)] \(message)")
    }

    // MARK: Modes

    static func system() {
        let state = SystemState()
        retained.append(state)
        log("permissions: \(state.permissions)  suspended: \(state.isSuspended)")
        state.start()
        Task { for await event in state.events { log("\(event)") } }
    }

    static func input() {
        let tracker = FocusTracker(policy: policy)
        let tap = InputTap(captureMouseMove: true, policy: policy) { [tracker] in tracker.current }
        retained += [tracker, tap]
        tracker.start()
        log("tap created: \(tap.start())")
        Task {
            var lastMove = ContinuousClock.now - .seconds(1)
            for await input in tap.inputs {
                if input.kind == .mouseMoved {
                    guard input.uptime - lastMove > .milliseconds(500) else { continue }
                    lastMove = input.uptime
                }
                log("\(input.kind) at (\(Int(input.x)), \(Int(input.y))) mods \(input.modifiers.rawValue) pid \(input.targetPID) window \(input.receiverWindowID.map(String.init) ?? "-")")
            }
        }
    }

    static func focus() {
        let tracker = FocusTracker(policy: policy)
        retained.append(tracker)
        tracker.start()
        Task {
            for await change in tracker.changes {
                log("\(change)")
                log("  snapshot: \(tracker.current)")
            }
        }
    }

    static func click() {
        // Clicks pass the tap whatever the focus; they are checked against the app under the pointer.
        let tap = InputTap(captureMouseMove: false, policy: policy) { .none }
        let attributor = ClickAttributor(policy: policy)
        retained.append(tap)
        log("tap created: \(tap.start())")
        Task {
            for await input in tap.inputs {
                guard case .mouseDown = input.kind else { continue }
                let started = ContinuousClock.now
                if let click = await attributor.attribute(input) {
                    log("click \(click.appName) — \(click.windowTitle) (\(ContinuousClock.now - started))")
                    log("  element: \(click.element.map(String.init(describing:)) ?? "nil")")
                    log("  url: \(click.browserURL ?? "nil")")
                } else {
                    log("click at (\(Int(input.x)), \(Int(input.y))) pid \(input.targetPID) dropped")
                }
            }
        }
    }

    static func text(delay: Double) async {
        log("reading the frontmost window in \(delay) s — switch to it now")
        try? await Task.sleep(for: .seconds(delay))
        guard let app = NSWorkspace.shared.frontmostApplication, let name = app.localizedName else {
            log("no frontmost app")
            return
        }
        let started = ContinuousClock.now
        let gate = FrameGate(policy: policy, probe: BrowserPrivacyProbe())
        let result = await WindowTextReader(policy: policy).read(pid: app.processIdentifier, appName: name) { gate.allowsBlocking($0) }
        log("walk took \(ContinuousClock.now - started)")
        switch result {
        case .text(let window):
            log("app: \(window.appName)  title: \(window.windowTitle ?? "nil")  identifier: \(window.windowIdentifier ?? "nil")")
            log("frame: \(window.windowFrame.map(String.init(describing:)) ?? "nil")  url: \(window.browserURL ?? "nil")")
            log("nodes: \(window.nodes.count)  bytes: \(window.text.utf8.count)  truncated: \(window.truncation.map(String.init(describing:)) ?? "no")")
            log("thin: \(TextQuality.isThin(nodes: window.nodes, windowTitle: window.windowTitle, browserURL: window.browserURL))")
            print(String(window.text.prefix(2000)))
        case .skipped(let target):
            log("skipped by privacy gate: \(target)")
        case .notFound:
            log("no window")
        }
        exit(0)
    }

    static func browser(request: Bool) async {
        let probe = BrowserPrivacyProbe()
        retained.append(probe)
        let browsers = probe.runningBrowsers()
        log("queryable running browsers: \(browsers.map { "\($0.browser.name)=\($0.granted ? "granted" : "not granted")" })")
        if request {
            for (browser, _) in browsers {
                log("\(browser.name): requested → \(await probe.requestPermission(bundleID: browser.bundleID))")
            }
        }
        let tracker = FocusTracker(policy: policy)
        retained.append(tracker)
        tracker.start()
        while true {
            try? await Task.sleep(for: .seconds(2))
            let focus = tracker.current
            let started = ContinuousClock.now
            let incognito = probe.isIncognito(appName: focus.appName, title: focus.windowTitle)
            var target = focus.privacyTarget
            target.browserSaysPrivate = incognito
            log("\(focus.appName ?? "?") — \(focus.windowTitle ?? "nil") id=\(focus.windowIdentifier ?? "nil"): browser says incognito \(incognito) (\(ContinuousClock.now - started)), allowsFrame \(policy.allowsFrame(target))")
        }
    }
}
