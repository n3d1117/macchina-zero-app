// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "ZeroKit",
    platforms: [.iOS("18.0"), .macOS("15.0")],
    products: [
        .library(name: "ZeroKitIOS", targets: ["ZeroKitIOS"]),
        .library(name: "ZeroKitMac", targets: ["ZeroKitMac"]),
    ],
    targets: [
        .target(name: "ZeroKitCore"),
        .target(name: "ZeroKitIOS", dependencies: ["ZeroKitCore"]),
        .target(name: "ZeroKitMac", dependencies: ["ZeroKitCore"]),
    ]
)
