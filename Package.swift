// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "FoldBar",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "FrostCore"),
        .executableTarget(name: "FoldBar", dependencies: ["FrostCore"]),
        .testTarget(name: "FoldBarTests", dependencies: ["FrostCore", "FoldBar"])
    ]
)
