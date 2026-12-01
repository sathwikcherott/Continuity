// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Continuity",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "ContinuityMac", targets: ["ContinuityMac"])],
    targets: [
        .target(name: "ContinuityCore"),
        .executableTarget(name: "ContinuityMac", dependencies: ["ContinuityCore"]),
        .testTarget(name: "ContinuityCoreTests", dependencies: ["ContinuityCore"])
    ]
)
