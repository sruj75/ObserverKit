// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeuroprodObserver",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "NeuroprodObserver", targets: ["NeuroprodObserver"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        // Pure logic + storage. Must not import AppKit, ApplicationServices, CoreGraphics or ScreenCaptureKit.
        .target(
            name: "ObserverCore",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")]
        ),
        // macOS system adapters (event tap, AX, ScreenCaptureKit, Vision).
        .target(
            name: "ObserverMac",
            dependencies: ["ObserverCore"]
        ),
        // Menu bar app: wiring, Recorder, CaptureEngine, UI.
        .executableTarget(
            name: "NeuroprodObserver",
            dependencies: ["ObserverCore", "ObserverMac"]
        ),
        .testTarget(
            name: "ObserverCoreTests",
            dependencies: ["ObserverCore"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
