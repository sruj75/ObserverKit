import AppKit
import ObserverCore
import ObserverKit
import ObserverMac

/// `observer-probe observer`: runs the whole observer headless until Ctrl+C, recording to
/// `AppDatabase.defaultDirectory`.
///
/// - Reads commands from stdin (`help` lists them). Prints the status line whenever it changes:
///   on `onStateChange`, after a browser-check request, and on a 3 s re-check that catches the
///   browser check and the Screen Recording relaunch flag, which announce nothing.
/// - Ctrl+C, SIGTERM or closing the terminal (SIGHUP) shuts the observer down cleanly (input
///   hooks removed, the open burst written) and then exits.
/// - Only pause and "Record typed text" change while running. The other options are saved to the
///   defaults and apply on the next start.
@MainActor
final class ObserverMode {
    /// The recording options by command name. A nil key applies at once; the others are saved.
    private static let options: [(name: String, key: String?, value: KeyPath<RecorderSettings, Bool>)] = [
        ("typedText", nil, \.recordTypedText),
        ("keystrokes", ObserverSettings.Key.captureKeystrokes, \.captureKeystrokes),
        ("mouseMoves", ObserverSettings.Key.captureMouseMove, \.captureMouseMove),
        ("clipboard", ObserverSettings.Key.captureClipboard, \.captureClipboard),
        ("clipboardContent", ObserverSettings.Key.captureClipboardContent, \.captureClipboardContent),
    ]

    private static let help = """
        commands:
          status                    print the status line
          pause | resume
          typedText on|off          applies at once
          \(options.filter { $0.key != nil }.map(\.name).joined(separator: "|")) on|off
                                    saved; applies on the next start
          request \((Permission.allCases.map(\.rawValue) + ["browserCheck"]).joined(separator: "|"))
        """

    private let pipeline: ObserverPipeline
    private var signalSources: [DispatchSourceSignal] = []
    private var lastStatus: String?
    private var stopping = false

    private init(pipeline: ObserverPipeline) {
        self.pipeline = pipeline
    }

    static func run() {
        let pipeline: ObserverPipeline
        do {
            pipeline = try ObserverPipeline()
        } catch {
            AdapterProbe.log("can't open the database: \(error)")
            exit(1)
        }
        let mode = ObserverMode(pipeline: pipeline)
        AdapterProbe.retained.append(mode)
        mode.start()
    }

    private func start() {
        handleTerminationSignals()
        pipeline.onStateChange = { [weak self] in Task { await self?.printStatus() } }
        pipeline.start()
        AdapterProbe.log("observer \(ObserverCore.version) recording to \(AppDatabase.defaultDirectory.path)")
        print(Self.help)
        Task {
            while !stopping {
                await printStatus()
                try? await Task.sleep(for: SystemState.permissionPollInterval)
            }
        }
        Task { await readCommands() }
    }

    // MARK: Commands

    private func readCommands() async {
        do {
            for try await line in FileHandle.standardInput.bytes.lines {
                await handle(line)
            }
        } catch {
            AdapterProbe.log("stdin closed: \(error)")
        }
    }

    private func handle(_ line: String) async {
        guard !stopping else { return }
        let words = line.split(separator: " ").map(String.init)
        guard let command = words.first else { return }
        guard words.count <= 2 else { return print(Self.help) }
        let argument = words.count == 2 ? words[1] : nil

        switch (command, argument) {
        case ("status", nil):
            await printStatus(force: true)
        case ("pause", nil):
            await pipeline.setUserPaused(true)
        case ("resume", nil):
            await pipeline.setUserPaused(false)
        case ("request", "browserCheck"):
            await requestBrowserCheck()
            await printStatus()
        case ("request", let name?):
            guard let permission = Permission(rawValue: name) else { return print(Self.help) }
            // A grant is announced by the 3 s re-check.
            pipeline.systemState.request(permission)
        case (let name, let value?):
            guard let option = Self.options.first(where: { $0.name == name }), let enabled = Self.flag(value) else {
                return print(Self.help)
            }
            if let key = option.key {
                UserDefaults.standard.set(enabled, forKey: key)
                AdapterProbe.log("\(name) \(value) saved; applies on the next start")
            } else {
                await pipeline.setRecordTypedText(enabled)
            }
        default:
            print(Self.help)
        }
    }

    private static func flag(_ value: String) -> Bool? {
        switch value {
        case "on": true
        case "off": false
        default: nil
        }
    }

    /// Asks each running Chrome-based browser that hasn't granted Automation; macOS shows its
    /// prompt once per browser. A browser denied earlier shows no prompt, so the Automation pane
    /// opens instead.
    private func requestBrowserCheck() async {
        let probe = pipeline.browserProbe
        guard case .needsPermission(let bundleIDs) = await Self.browserCheck(probe) else {
            return AdapterProbe.log("browserCheck: nothing to ask (no browser running, or all granted)")
        }
        var deniedEarlier = false
        for bundleID in bundleIDs {
            if await probe.requestPermission(bundleID: bundleID) == .deniedEarlier { deniedEarlier = true }
        }
        if deniedEarlier {
            NSWorkspace.shared.open(Permission.automationSettingsURL)
        }
    }

    // MARK: Status

    /// Prints the status line if it differs from the last one printed, or always with `force`.
    private func printStatus(force: Bool = false) async {
        let browser = switch await Self.browserCheck(pipeline.browserProbe) {
        case .allowed: "granted"
        case .needsPermission: "notGranted"
        case .noBrowserRunning: "unavailable"
        }
        let settings = pipeline.settings
        let options = Self.options.map { "\($0.name)=\(settings.recorder[keyPath: $0.value] ? "on" : "off")" }
        let system = pipeline.systemState
        let permissions = Permission.allCases.map { permission in
            let state = if permission == .screenRecording && system.screenRecordingNeedsRelaunch {
                "needsRelaunch"
            } else {
                system.permissions[permission] ? "granted" : "notGranted"
            }
            return "\(permission.rawValue)=\(state)"
        }
        let status = ([settings.userPaused ? "paused" : "recording"] + options + permissions
            + ["browserCheck=\(browser)"]).joined(separator: " ")
        guard force || status != lastStatus else { return }
        lastStatus = status
        AdapterProbe.log("status: \(status)")
    }

    /// Talks to each running browser, so it runs off the main thread. Never prompts.
    private static func browserCheck(_ probe: BrowserPrivacyProbe) async -> BrowserCheckState {
        await Task.detached { BrowserCheckState(browsers: probe.runningBrowsers()) }.value
    }

    // MARK: Shutdown

    private func handleTerminationSignals() {
        for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated { self?.shutDown() }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    /// A second signal while shutting down is ignored: the first one finishes and exits.
    private func shutDown() {
        guard !stopping else { return }
        stopping = true
        AdapterProbe.log("shutting down")
        Task {
            await pipeline.shutdown()
            AdapterProbe.log("stopped")
            exit(0)
        }
    }
}
