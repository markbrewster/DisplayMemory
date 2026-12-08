// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DisplayMemory",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure layout logic: no AppKit, fully unit tested.
        .target(name: "DisplayMemoryCore"),
        // The menu bar app: Accessibility, CoreGraphics display config, UI.
        .executableTarget(name: "DisplayMemory", dependencies: ["DisplayMemoryCore"]),
        .testTarget(name: "DisplayMemoryCoreTests", dependencies: ["DisplayMemoryCore"]),
    ]
)
