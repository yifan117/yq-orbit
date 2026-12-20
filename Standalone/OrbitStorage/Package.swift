// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OrbitStorage",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StorageCore"),
        .executableTarget(name: "OrbitStorage", dependencies: ["StorageCore"]),
        .executableTarget(name: "StorageChecks", dependencies: ["StorageCore"], path: "Tests/StorageCoreTests")
    ]
)
