import AppKit
import ObserverCore
import ObserverMac

// Placeholder entry point; replaced by the menu bar AppDelegate in task 8.1.
// `--probe <mode>` runs one macOS adapter for manual verification (see AdapterProbe).
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--probe"), index + 1 < arguments.count {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    MainActor.assumeIsolated {
        AdapterProbe.run(arguments[index + 1], arguments: Array(arguments.dropFirst(index + 2)))
    }
    app.run()
} else {
    print("Neuroprod Observer \(ObserverCore.version)")
    print("usage: NeuroprodObserver --probe <\(MainActor.assumeIsolated { AdapterProbe.modes.joined(separator: "|") })>")
}
