// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIDock",
    platforms: [.macOS(.v14)],
    targets: [
        // UI-independent logic: models, provider contract, store, settings keys.
        .target(name: "AIDockCore"),
        // The Dock app (AppKit + SwiftUI).
        .executableTarget(name: "AIDock", dependencies: ["AIDockCore"]),
        .testTarget(name: "AIDockCoreTests", dependencies: ["AIDockCore"]),
    ]
)
