// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "T3Swift",
  platforms: [.macOS(.v15)],
  products: [
    .executable(name: "T3App", targets: ["T3App"]),
    .executable(name: "t3-parity", targets: ["t3-parity"]),
  ],
  dependencies: [
    // Full xterm emulation for the terminal panel (the web uses ghostty-wasm).
    .package(url: "https://github.com/migueldeicaza/SwiftTerm", .upToNextMinor(from: "1.21.0")),
  ],
  targets: [
    .target(name: "T3Core"),
    .target(name: "T3Net", dependencies: ["T3Core"]),
    .executableTarget(
      name: "T3App", dependencies: ["T3Core", "T3Net", .product(name: "SwiftTerm", package: "SwiftTerm")],
      // `webLineBreaks` uses a symbol that a later macOS may drop.
      linkerSettings: [.unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "SwiftUI"])]),
    .executableTarget(name: "t3-parity", dependencies: ["T3Core", "T3Net"]),
  ]
)
