// swift-tools-version:5.9
import PackageDescription

// CI copia modules/enlace/ios/Core en Sources/Core.
let package = Package(
  name: "Core", platforms: [.macOS(.v13)],
  targets: [.target(name: "Core"), .testTarget(name: "CoreTests", dependencies: ["Core"])])
