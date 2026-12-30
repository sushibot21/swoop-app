// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Swoop",
    platforms: [.macOS(.v14)],
    targets: [
        // Pure logic: parsing, grounding, prompts, stream decoding. No AppKit, fully testable.
        .target(name: "SwoopCore"),
        // The menu-bar app: hotkeys, speech, Accessibility, input events, overlay, model client.
        .executableTarget(name: "Swoop", dependencies: ["SwoopCore"]),
        .testTarget(name: "SwoopCoreTests", dependencies: ["SwoopCore"]),
    ]
)
