// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "MixCamIOS",
    platforms: [
        .iOS(.v17),
        .macOS(.v13)
    ],
    products: [
        .library(name: "MixCamCore", targets: ["MixCamCore"])
    ],
    dependencies: [
        // Stage 1 SRT transport dependency (MPL-2.0 compatible dynamic/source integration):
        // .package(url: "https://github.com/HaishinKit/HaishinKit.swift.git", from: "1.9.0")
    ],
    targets: [
        .target(
            name: "MixCamCore",
            path: "MixCam/Core"
        ),
        .testTarget(
            name: "MixCamCoreTests",
            dependencies: ["MixCamCore"],
            path: "Tests/MixCamCoreTests"
        )
    ]
)
