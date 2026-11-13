// swift-tools-version:6.0
import Foundation
import PackageDescription

// PHASE_LEGACY=1 builds the macOS 12–14 variant (see scripts/build-app.sh --dist).
let legacy = ProcessInfo.processInfo.environment["PHASE_LEGACY"] != nil

let package = Package(
    name: "Phase",
    platforms: [legacy ? .macOS(.v12) : .macOS(.v15)],
    products: [
        .executable(name: "Phase", targets: ["Phase"]),
        .executable(name: "phase-mcp", targets: ["phase-mcp"]),
        .library(name: "PhaseCore", targets: ["PhaseCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", .upToNextMinor(from: "1.20.0")),
    ],
    targets: [
        .target(name: "PhaseCore"),
        .executableTarget(name: "Phase", dependencies: ["PhaseCore", .product(name: "SwiftTerm", package: "SwiftTerm")]),
        .executableTarget(name: "phase-mcp"),
        .testTarget(name: "PhaseCoreTests", dependencies: ["PhaseCore"]),
    ],
    swiftLanguageModes: [.v5]
)
