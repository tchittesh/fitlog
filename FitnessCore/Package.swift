// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FitnessCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FitnessCore", targets: ["FitnessCore"])],
    targets: [
        .target(name: "FitnessCore", swiftSettings: [.enableUpcomingFeature("BareSlashRegexLiterals")]),
        // Turns saved JEFIT pages into App/Resources/presets.json.
        .executableTarget(name: "plan-tool", dependencies: ["FitnessCore"]),
        .testTarget(name: "FitnessCoreTests", dependencies: ["FitnessCore"]),
    ]
)
