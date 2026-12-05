// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PanelPilot",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DDCTransport", targets: ["DDCTransport"]),
        .library(name: "PanelPilotCore", targets: ["PanelPilotCore"]),
        .library(name: "PresetEngine", targets: ["PresetEngine"]),
        .library(name: "HDRAdapter", targets: ["HDRAdapter"]),
        .library(name: "MediaObserver", targets: ["MediaObserver"]),
        .executable(name: "panelpilot", targets: ["panelpilot"]),
        .executable(name: "PanelPilotApp", targets: ["PanelPilotApp"]),
    ],
    targets: [
        .target(name: "DDCTransport", path: "Sources/DDCTransport"),
        .target(name: "PanelPilotCore", path: "Sources/PanelPilotCore"),
        .target(
            name: "PresetEngine",
            dependencies: ["PanelPilotCore"],
            path: "Sources/PresetEngine",
            resources: [.process("Resources")]
        ),
        .target(name: "HDRAdapter", path: "Sources/HDRAdapter"),
        .target(name: "MediaObserver", path: "Sources/MediaObserver"),
        .executableTarget(
            name: "panelpilot",
            dependencies: ["DDCTransport", "PanelPilotCore", "PresetEngine", "HDRAdapter", "MediaObserver"],
            path: "Sources/panelpilot"
        ),
        .executableTarget(
            name: "PanelPilotApp",
            dependencies: ["DDCTransport", "PanelPilotCore", "PresetEngine", "HDRAdapter", "MediaObserver"],
            path: "Sources/PanelPilotApp"
        ),
        .testTarget(
            name: "PanelPilotTests",
            dependencies: ["DDCTransport", "PanelPilotCore", "PresetEngine", "HDRAdapter", "MediaObserver"],
            path: "Tests/PanelPilotTests"
        ),
    ]
)
