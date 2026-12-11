import AppKit
import ObserverCore

// Runs the menu bar app (`AppDelegate`). `--probe <mode>` runs one macOS adapter for manual
// verification instead (see AdapterProbe).
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
let app = NSApplication.shared
// Info.plist's LSUIElement does this for the bundled app; this covers `swift run`.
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
    MainActor.assumeIsolated { MenuBarApp.start() }
}
app.run()

/// Keeps the app delegate alive: `NSApplication.delegate` is weak.
@MainActor
enum MenuBarApp {
    static var delegate: AppDelegate?

    static func start() {
        let delegate = AppDelegate()
        self.delegate = delegate
        NSApplication.shared.delegate = delegate
    }
}
