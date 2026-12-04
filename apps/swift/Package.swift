// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "T3Swift",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "t3-parity", targets: ["t3-parity"]),
  ],
  targets: [
    .target(name: "T3Core"),
    .target(name: "T3Net", dependencies: ["T3Core"]),
    .executableTarget(name: "t3-parity", dependencies: ["T3Core", "T3Net"]),
  ]
)
