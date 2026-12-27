// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Photery",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Photery", targets: ["Photery"]),
        .executable(name: "photery-cli", targets: ["photery-cli"]),
    ],
    targets: [
        // All image maths, file reading and exporting. No UI code in here.
        .target(name: "PhoteryCore"),
        // The Mac app.
        .executableTarget(name: "Photery", dependencies: ["PhoteryCore"]),
        // Runs the same engine from Terminal; used for checks and batch work.
        .executableTarget(name: "photery-cli", dependencies: ["PhoteryCore"]),
        .testTarget(name: "PhoteryCoreTests", dependencies: ["PhoteryCore"]),
    ]
)
