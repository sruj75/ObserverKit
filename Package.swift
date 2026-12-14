// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ObserverKit",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ObserverKit", targets: ["ObserverKit"]),
        .executable(name: "observer-probe", targets: ["ObserverProbe"]),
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
        // The library: pipeline wiring, Recorder, CaptureEngine.
        .target(
            name: "ObserverKit",
            dependencies: ["ObserverCore", "ObserverMac"]
        ),
        // Developer-only probe: runs single adapters, or the whole observer headless.
        .executableTarget(
            name: "ObserverProbe",
            dependencies: ["ObserverKit", "ObserverCore", "ObserverMac"]
        ),
        .testTarget(
            name: "ObserverCoreTests",
            dependencies: ["ObserverCore"]
        ),
        // Interface tests: only the public door (`import ObserverKit`, never @testable).
        .testTarget(
            name: "ObserverKitTests",
            dependencies: ["ObserverKit"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
