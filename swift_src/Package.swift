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
        .executable(name: "NetPilotApp", targets: ["NetPilotGUI"])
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
                .linkedFramework("CoreBluetooth"),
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
        .testTarget(
            name: "NetPilotCoreTests",
            dependencies: ["NetPilotCore"],
            path: "Tests/NetPilotCoreTests"
        )
    ]
)
