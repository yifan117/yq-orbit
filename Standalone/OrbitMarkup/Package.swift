// swift-tools-version: 5.10
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "OrbitMarkup",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "OrbitMarkup")
    ]
)
