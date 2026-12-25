// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Gulal",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Gulal", targets: ["Gulal"]),
        .executable(name: "gulal-cli", targets: ["gulal-cli"]),
    ],
    targets: [
        // All image maths, file reading and exporting. No UI code in here.
        .target(name: "GulalCore"),
        // The Mac app.
        .executableTarget(name: "Gulal", dependencies: ["GulalCore"]),
        // Runs the same engine from Terminal; used for checks and batch work.
        .executableTarget(name: "gulal-cli", dependencies: ["GulalCore"]),
        .testTarget(name: "GulalCoreTests", dependencies: ["GulalCore"]),
    ]
)
