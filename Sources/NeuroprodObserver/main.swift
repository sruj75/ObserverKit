import AppKit
import ObserverCore
import ObserverMac

// Runs the recording pipeline headless until the menu bar app (task 8.1) replaces this entry
// point. Ctrl+C or SIGTERM shuts it down cleanly. `--probe <mode>` runs one macOS adapter for
// manual verification instead (see AdapterProbe).
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
if let index = arguments.firstIndex(of: "--probe") {
    guard index + 1 < arguments.count else {
        print("usage: NeuroprodObserver [--probe <\(MainActor.assumeIsolated { AdapterProbe.modes.joined(separator: "|") })>]")
        exit(2)
    }
    MainActor.assumeIsolated {
        AdapterProbe.run(arguments[index + 1], arguments: Array(arguments.dropFirst(index + 2)))
    }
} else {
    MainActor.assumeIsolated { Headless.start() }
}
app.run()

/// Keeps the pipeline and its signal sources alive.
@MainActor
enum Headless {
    static var pipeline: ObserverPipeline?
    static var signalSources: [DispatchSourceSignal] = []

    static func start() {
        do {
            let pipeline = try ObserverPipeline()
            self.pipeline = pipeline
            pipeline.start()
            print("Neuroprod Observer \(ObserverCore.version): recording to \(AppDatabase.defaultDirectory.path)")
            print("permissions: \(pipeline.systemState.permissions); paused: \(pipeline.settings.userPaused). Ctrl+C to stop.")
        } catch {
            print("failed to open the database: \(error)")
            exit(1)
        }
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { stop() }
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private static var stopping = false

    private static func stop() {
        guard !stopping, let pipeline else { exit(0) }
        stopping = true
        print("stopping…")
        Task {
            await pipeline.shutdown()
            exit(0)
        }
    }
}
