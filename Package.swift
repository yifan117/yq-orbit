// swift-tools-version: 5.10
import PackageDescription

let package = Package(
  name: "Orbit",
  platforms: [.macOS(.v14)],
  dependencies: [
    .package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.0"),
    .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.6"),
    .package(url: "https://github.com/airbnb/lottie-ios.git", exact: "4.5.2"),
  ],
  targets: [
    .executableTarget(name: "Orbit", dependencies: [
      .product(name: "Sparkle", package: "Sparkle"),
      .product(name: "SwiftTerm", package: "SwiftTerm"),
      .product(name: "Lottie", package: "lottie-ios"),
    ]),
    .testTarget(name: "OrbitTests", dependencies: ["Orbit"]),
  ]
)
