// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BLEProxLock",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ProxCore", targets: ["ProxCore"]),
        .library(name: "ProxScreen", targets: ["ProxScreen"]),
        .executable(name: "ProxScannerCheck", targets: ["ProxScannerCheck"]),
        .executable(name: "ProxLockApp", targets: ["ProxLockApp"]),
        .executable(name: "ProxScreenCheck", targets: ["ProxScreenCheck"])
    ],
    targets: [
        .target(name: "ProxCore"),
        .target(name: "ProxScreen", dependencies: ["ProxCore"]),
        .executableTarget(name: "ProxLockApp", dependencies: ["ProxCore", "ProxScreen"]),
        .executableTarget(name: "ProxScreenCheck", dependencies: ["ProxCore", "ProxScreen"]),
        .executableTarget(name: "ProxScannerCheck", dependencies: ["ProxCore"]),
        .testTarget(name: "ProxCoreTests", dependencies: ["ProxCore"]),
        .testTarget(name: "ProxScreenTests", dependencies: ["ProxScreen"])
    ]
)
