import AppKit
import ObserverCore
import ObserverMac

/// The status item and its menu (task 8.1, observer-app spec).
///
/// - The icon shows `RecordingIndicator`: recording, paused, or a permission missing.
/// - The menu holds: today's counts, Pause/Resume, "Record Typed Text", a row per permission
///   (opening System Settings, or "Relaunch to Apply" when a Screen Recording grant needs a
///   restart), the "Private-window check for Chrome-based browsers" row (the only place that
///   requests Automation permission), Open Data Folder and Quit.
/// - While the menu is open, the counts and the browser row reload every 2 s; the icon and rows
///   also refresh whenever the pipeline reports a change (`onStateChange`).
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private let pipeline: ObserverPipeline
    private let relaunch: () -> Void
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let menu = NSMenu()

    private let stateItem = NSMenuItem()
    private let countsItem = NSMenuItem()
    private let pauseItem = NSMenuItem()
    private let typedTextItem = NSMenuItem(title: "Record Typed Text", action: nil, keyEquivalent: "")
    private var permissionItems: [Permission: NSMenuItem] = [:]
    private let browserItem = NSMenuItem()

    private var counts: ActivityCounts?
    private var browserCheck = BrowserCheckState.noBrowserRunning
    private var refreshTimer: Timer?
    private var reloading: Task<Void, Never>?

    static let refreshInterval: TimeInterval = 2
    static let browserCheckTitle = "Private-window check for Chrome-based browsers"

    init(pipeline: ObserverPipeline, relaunch: @escaping () -> Void) {
        self.pipeline = pipeline
        self.relaunch = relaunch
        super.init()
        buildMenu()
        statusItem.menu = menu
        menu.delegate = self
        pipeline.onStateChange = { [weak self] in self?.refresh() }
        refresh()
    }

    // MARK: Building

    private func buildMenu() {
        menu.autoenablesItems = false
        stateItem.isEnabled = false
        countsItem.isEnabled = false
        menu.addItem(stateItem)
        menu.addItem(countsItem)
        menu.addItem(.separator())

        pauseItem.target = self
        pauseItem.action = #selector(togglePause)
        typedTextItem.target = self
        typedTextItem.action = #selector(toggleTypedText)
        menu.addItem(pauseItem)
        menu.addItem(typedTextItem)
        menu.addItem(.separator())

        menu.addItem(.sectionHeader(title: "Permissions"))
        for permission in Permission.allCases {
            let item = NSMenuItem()
            item.target = self
            item.representedObject = permission
            permissionItems[permission] = item
            menu.addItem(item)
        }
        browserItem.target = self
        menu.addItem(browserItem)
        menu.addItem(.separator())

        let dataItem = NSMenuItem(title: "Open Data Folder", action: #selector(openDataFolder), keyEquivalent: "")
        dataItem.target = self
        menu.addItem(dataItem)
        let quitItem = NSMenuItem(title: "Quit Neuroprod Observer", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: Refreshing

    /// Renders the icon and every row from the current state.
    private func refresh() {
        let permissions = pipeline.systemState.permissions
        let paused = pipeline.settings.userPaused
        let indicator = RecordingIndicator(userPaused: paused, permissions: permissions)

        let (symbol, status) = switch indicator {
        case .recording: ("record.circle", "Recording")
        case .paused: ("pause.circle", "Paused")
        case .missingPermission: ("exclamationmark.triangle", "Recording — permission missing")
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Neuroprod Observer: \(status)")
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = "Neuroprod Observer — \(status)"
        stateItem.title = status

        countsItem.title = counts.map {
            "Today: \($0.frames.formatted()) frames · \($0.events.formatted()) events"
        } ?? "Today: —"
        pauseItem.title = paused ? "Resume Recording" : "Pause Recording"
        typedTextItem.state = pipeline.settings.recorder.recordTypedText ? .on : .off

        let needsRelaunch = pipeline.systemState.screenRecordingNeedsRelaunch
        for (permission, item) in permissionItems {
            switch PermissionRowState(permission, permissions: permissions, screenRecordingNeedsRelaunch: needsRelaunch) {
            case .granted:
                render(item, title: permission.displayName, granted: true, action: nil)
            case .notGranted:
                render(item, title: "\(permission.displayName) — Grant…", granted: false, action: #selector(requestPermission))
            case .relaunchToApply:
                render(item, title: "\(permission.displayName) — Relaunch to Apply", granted: false, action: #selector(relaunchToApply))
            }
        }

        switch browserCheck {
        case .allowed:
            render(browserItem, title: Self.browserCheckTitle, granted: true, action: nil)
        case .noBrowserRunning:
            render(browserItem, title: "\(Self.browserCheckTitle) — open a browser to allow", granted: false, action: nil)
        case .needsPermission:
            render(browserItem, title: "\(Self.browserCheckTitle) — Allow…", granted: false, action: #selector(allowBrowserCheck))
        }
    }

    private func render(_ item: NSMenuItem, title: String, granted: Bool, action: Selector?) {
        item.title = title
        item.state = granted ? .on : .off
        item.action = action
        item.isEnabled = action != nil
    }

    /// Reloads today's counts and the running browsers' Automation status off the main thread:
    /// the count is a database read and `runningBrowsers()` talks to each browser.
    private func reload() {
        guard reloading == nil else { return }
        let (database, probe) = (pipeline.database, pipeline.browserProbe)
        reloading = Task {
            async let counts = Task.detached { try? database.todayCounts() }.value
            async let browsers = Task.detached { probe.runningBrowsers() }.value
            if let counts = await counts { self.counts = counts }
            browserCheck = BrowserCheckState(browsers: await browsers)
            reloading = nil
            refresh()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        pipeline.systemState.refreshPermissions()
        refresh()
        reload()
        let timer = Timer(timeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                self.reload()
            }
        }
        // `.common` includes the event-tracking mode the run loop is in while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    func menuDidClose(_ menu: NSMenu) {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    // MARK: Actions

    @objc private func togglePause() {
        let paused = !pipeline.settings.userPaused
        Task { await pipeline.setUserPaused(paused) }
    }

    @objc private func toggleTypedText() {
        let enabled = !pipeline.settings.recorder.recordTypedText
        Task { await pipeline.setRecordTypedText(enabled) }
    }

    /// macOS's prompt the first time, then the System Settings pane (`SystemState.request`).
    @objc private func requestPermission(_ sender: NSMenuItem) {
        guard let permission = sender.representedObject as? Permission else { return }
        pipeline.systemState.request(permission)
    }

    @objc private func relaunchToApply() {
        relaunch()
    }

    /// Asks each running browser that hasn't granted Automation permission; macOS shows its
    /// prompt once per browser. A browser denied earlier shows no prompt, so the Automation pane
    /// opens instead.
    @objc private func allowBrowserCheck() {
        guard case .needsPermission(let bundleIDs) = browserCheck else { return }
        let probe = pipeline.browserProbe
        Task {
            var deniedEarlier = false
            for bundleID in bundleIDs {
                if await probe.requestPermission(bundleID: bundleID) == .deniedEarlier { deniedEarlier = true }
            }
            if deniedEarlier {
                NSWorkspace.shared.open(Permission.automationSettingsURL)
            }
            reload()
        }
    }

    @objc private func openDataFolder() {
        NSWorkspace.shared.open(AppDatabase.defaultDirectory)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
