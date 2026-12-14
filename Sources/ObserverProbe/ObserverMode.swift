import AppKit
import ObserverKit

/// `observer-probe observer`: runs the whole observer headless until Ctrl+C, recording to
/// `Observer.dataDirectory`. It drives the observer only through its public door.
///
/// - Reads commands from stdin (`help` lists them). Prints the status line on every
///   `onStatusChange`, and on `status`.
/// - Ctrl+C, SIGTERM or closing the terminal (SIGHUP) shuts the observer down cleanly (input
///   hooks removed, the open burst written) and then exits.
@MainActor
final class ObserverMode {
    /// The recording options by command name.
    private static let options: [(name: String, value: WritableKeyPath<RecordingOptions, Bool>)] = [
        ("typedText", \.typedText),
        ("keystrokes", \.keystrokes),
        ("mouseMoves", \.mouseMoves),
        ("clipboard", \.clipboard),
        ("clipboardContent", \.clipboardContent),
    ]

    private static let help = """
        commands:
          status                    print the status line
          pause | resume
          \(options.map(\.name).joined(separator: "|")) on|off
          request \(Permission.allCases.map { "\($0)" }.joined(separator: "|"))
        """

    private let observer: Observer
    private var signalSources: [DispatchSourceSignal] = []
    private var stopping = false

    private init(observer: Observer) {
        self.observer = observer
    }

    static func run() {
        let observer: Observer
        do {
            observer = try Observer()
        } catch {
            AdapterProbe.log("can't open the database: \(error)")
            exit(1)
        }
        let mode = ObserverMode(observer: observer)
        AdapterProbe.retained.append(mode)
        mode.start()
    }

    private func start() {
        handleTerminationSignals()
        observer.onStatusChange = { Self.printStatus($0) }
        observer.start()
        AdapterProbe.log("observer recording to \(Observer.dataDirectory.path)")
        print(Self.help)
        Self.printStatus(observer.status)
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
            Self.printStatus(observer.status)
        case ("pause", nil):
            await observer.setPaused(true)
        case ("resume", nil):
            await observer.setPaused(false)
        case ("request", let name?):
            guard let permission = Permission.allCases.first(where: { "\($0)" == name }) else { return print(Self.help) }
            observer.requestPermission(permission)
        case (let name, let value?):
            guard let option = Self.options.first(where: { $0.name == name }), let enabled = Self.flag(value) else {
                return print(Self.help)
            }
            var options = observer.status.options
            options[keyPath: option.value] = enabled
            await observer.setRecordingOptions(options)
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

    // MARK: Status

    private static func printStatus(_ status: ObserverStatus) {
        let options = Self.options.map { "\($0.name)=\(status.options[keyPath: $0.value] ? "on" : "off")" }
        let permissions = Permission.allCases.map { "\($0)=\(status[$0])" }
        let line = ([status.isPaused ? "paused" : "recording"] + options + permissions).joined(separator: " ")
        AdapterProbe.log("status: \(line)")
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
            await observer.shutdown()
            AdapterProbe.log("stopped")
            exit(0)
        }
    }
}
