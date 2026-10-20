// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Phase",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Phase", targets: ["Phase"]),
        .executable(name: "phase-mcp", targets: ["phase-mcp"]),
        .library(name: "PhaseCore", targets: ["PhaseCore"]),
    ],
    targets: [
        .target(name: "PhaseCore"),
        .executableTarget(name: "Phase", dependencies: ["PhaseCore"]),
        .executableTarget(name: "phase-mcp"),
        .testTarget(name: "PhaseCoreTests", dependencies: ["PhaseCore"]),
    ]
)
