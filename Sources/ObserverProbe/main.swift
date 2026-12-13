import AppKit

// `observer-probe <mode> [args]`: runs one macOS adapter, or the whole observer headless, for
// manual verification (see AdapterProbe).
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count >= 2 else {
    print("usage: observer-probe <\(MainActor.assumeIsolated { AdapterProbe.modes.joined(separator: "|") })> [args]")
    exit(2)
}
let app = NSApplication.shared
// No Dock icon or menu bar while the probe runs.
app.setActivationPolicy(.accessory)
MainActor.assumeIsolated {
    AdapterProbe.run(arguments[1], arguments: Array(arguments.dropFirst(2)))
}
app.run()
