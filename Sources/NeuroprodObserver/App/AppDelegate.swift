import AppKit
import ObserverCore
import os

/// The menu bar app (task 8.1): starts the pipeline at launch and shuts it down cleanly on quit.
///
/// - Recording starts at launch with whatever permissions are granted, unless the user paused it
///   before quitting (`userPaused` is persisted).
/// - Every way of quitting goes through `applicationShouldTerminate`: the menu's Quit, logout,
///   and SIGINT/SIGTERM when run from a terminal. It replies only after
///   `ObserverPipeline.shutdown()`, so input hooks are removed and the open burst is written first.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var pipeline: ObserverPipeline?
    private var menuBar: MenuBarController?
    private var signalSources: [DispatchSourceSignal] = []
    private var relaunchAfterShutdown = false
    private var shutdown: Task<Void, Never>?

    static let logger = Logger(subsystem: "com.neuroprod.observer", category: "app")

    func applicationDidFinishLaunching(_ notification: Notification) {
        handleTerminationSignals()
        let pipeline: ObserverPipeline
        do {
            pipeline = try ObserverPipeline()
        } catch {
            Self.logger.error("failed to open the database: \(String(describing: error), privacy: .public)")
            let alert = NSAlert()
            alert.messageText = "Neuroprod Observer can't open its database"
            alert.informativeText = "\(error.localizedDescription)\n\n\(AppDatabase.defaultDirectory.path)"
            NSApp.activate()
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.pipeline = pipeline
        menuBar = MenuBarController(pipeline: pipeline) { [weak self] in self?.relaunch() }
        pipeline.start()
        Self.logger.info("Neuroprod Observer \(ObserverCore.version, privacy: .public) recording to \(AppDatabase.defaultDirectory.path, privacy: .public)")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let pipeline else { return .terminateNow }
        // A second request (another Ctrl+C) waits for the shutdown already running.
        if shutdown == nil {
            shutdown = Task {
                await pipeline.shutdown()
                if relaunchAfterShutdown {
                    await openNewInstance()
                }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// Quits, and opens the app again once the pipeline has shut down. Outside an app bundle there
    /// is nothing to reopen, so it only quits.
    private func relaunch() {
        relaunchAfterShutdown = Bundle.main.bundleURL.pathExtension == "app"
        NSApp.terminate(nil)
    }

    private func openNewInstance() async {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = false
        do {
            _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        } catch {
            Self.logger.error("relaunch failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Ctrl+C or SIGTERM quits through `applicationShouldTerminate`, like the menu's Quit.
    ///
    /// `terminate:` is deferred to a run loop timer: called from this main-queue callout, its wait
    /// for `.terminateLater` could never drain the main queue, where the shutdown task runs.
    private func handleTerminationSignals() {
        for signalNumber in [SIGINT, SIGTERM] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated {
                    NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0, inModes: [.common])
                }
            }
            source.resume()
            signalSources.append(source)
        }
    }
}
