// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TrailCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "TrailCore", targets: ["TrailCore"])],
    targets: [.target(name: "TrailCore"), .testTarget(name: "TrailCoreTests", dependencies: ["TrailCore"])]
)
