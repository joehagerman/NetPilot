// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NetPilot",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "NetPilotCore", targets: ["NetPilotCore"]),
        .executable(name: "netpilot", targets: ["NetPilotCLI"]),
        .executable(name: "NetPilotApp", targets: ["NetPilotGUI"]),
        .executable(name: "netpilot-mcp", targets: ["NetPilotMCP"])
    ],
    targets: [
        .target(
            name: "NetPilotCore",
            dependencies: [],
            path: "Sources/NetPilotCore",
            linkerSettings: [
                .linkedFramework("FoundationModels"),
                .linkedFramework("CoreWLAN"),
                .linkedFramework("Network"),
                .linkedFramework("SystemConfiguration")
            ]
        ),
        .executableTarget(
            name: "NetPilotCLI",
            dependencies: ["NetPilotCore"],
            path: "Sources/NetPilotCLI"
        ),
        .executableTarget(
            name: "NetPilotGUI",
            dependencies: ["NetPilotCore"],
            path: "Sources/NetPilotGUI"
        ),
        .target(
            name: "NetPilotMCPCore",
            dependencies: ["NetPilotCore"],
            path: "Sources/NetPilotMCPCore"
        ),
        .executableTarget(
            name: "NetPilotMCP",
            dependencies: ["NetPilotCore", "NetPilotMCPCore"],
            path: "Sources/NetPilotMCP"
        ),
        .testTarget(
            name: "NetPilotCoreTests",
            dependencies: ["NetPilotCore", "NetPilotMCPCore"],
            path: "Tests/NetPilotCoreTests",
            resources: [
                .copy("Resources/optimization_library.json"),
                .copy("Resources/afm_prompts.json")
            ]
        )
    ]
)
