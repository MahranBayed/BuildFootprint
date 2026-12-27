// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "BuildFootprint",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FootprintCore", targets: ["FootprintCore"]),
        .executable(name: "BuildFootprint", targets: ["BuildFootprint"]),
        .executable(name: "footprint", targets: ["footprint"])
    ],
    targets: [
        .target(name: "FootprintCore"),
        .executableTarget(name: "BuildFootprint", dependencies: ["FootprintCore"]),
        .executableTarget(name: "footprint", dependencies: ["FootprintCore"]),
        .testTarget(name: "FootprintCoreTests", dependencies: ["FootprintCore"]),
        .testTarget(name: "BuildFootprintViewTests", dependencies: ["BuildFootprint", "FootprintCore"])
    ]
)
