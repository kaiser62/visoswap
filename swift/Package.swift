// swift-tools-version:5.9
import PackageDescription

// VisoSwap native client. `VisoSwapCore` is platform-neutral (Foundation only)
// so an iOS target can reuse it; `VisoSwapMac` is the macOS SwiftUI app.
let package = Package(
    name: "VisoSwap",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "VisoSwapCore", targets: ["VisoSwapCore"]),
        .executable(name: "VisoSwapMac", targets: ["VisoSwapMac"]),
        .executable(name: "visoswap-smoke", targets: ["visoswap-smoke"]),
    ],
    targets: [
        .target(name: "VisoSwapCore"),
        .executableTarget(name: "VisoSwapMac", dependencies: ["VisoSwapCore"]),
        .executableTarget(name: "visoswap-smoke", dependencies: ["VisoSwapCore"]),
        .testTarget(name: "VisoSwapCoreTests", dependencies: ["VisoSwapCore"]),
    ]
)
