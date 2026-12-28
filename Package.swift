// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "NightglassKit", platforms: [.iOS(.v17), .macOS(.v13)],
    products: [.library(name: "NightCore", targets: ["NightCore"])],
    targets: [
        .target(
            name: "SensorIO", cSettings: [.define("MINIZIP_FOPEN_NO_64"), .define("NOUNCRYPT")],
            linkerSettings: [.linkedLibrary("z")]),
        .target(name: "NightCore", dependencies: ["SensorIO"], path: "Sources/Core"),
        .testTarget(
            name: "NightCoreTests", dependencies: ["NightCore"], path: "Tests", resources: [.copy("Fixtures")]),
    ])
