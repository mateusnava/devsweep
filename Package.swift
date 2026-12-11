// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Devsweep",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "DevsweepCore"),
        .executableTarget(name: "Devsweep", dependencies: ["DevsweepCore"]),
        .testTarget(name: "DevsweepCoreTests", dependencies: ["DevsweepCore"]),
    ]
)
