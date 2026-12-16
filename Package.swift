// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "BiliMac",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "BiliMacState",
            path: "Sources/BiliMacState"
        ),
        .executableTarget(
            name: "BiliMac",
            dependencies: ["BiliMacState"],
            path: "Sources/BiliMac",
            linkerSettings: [
                .linkedFramework("AVKit"),
                .linkedFramework("VideoToolbox"),
            ]
        ),
        .testTarget(
            name: "BiliMacStateTests",
            dependencies: ["BiliMacState"],
            path: "Tests/BiliMacStateTests"
        ),
    ]
)
