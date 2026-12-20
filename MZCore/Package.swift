// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MZCore",
    platforms: [.iOS(.v26), .macOS(.v26)],
    products: [
        .library(name: "MZCore", targets: ["MZCore"]),
    ],
    targets: [
        .target(name: "MZCore"),
        .testTarget(name: "MZCoreTests", dependencies: ["MZCore"]),
    ]
)
