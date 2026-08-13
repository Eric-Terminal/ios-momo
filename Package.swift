// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "ClashVergeIOSModules",
    defaultLocalization: "zh-Hans",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "AppCore", targets: ["AppCore"]),
        .library(name: "TunnelCore", targets: ["TunnelCore"]),
        .library(name: "MihomoKit", targets: ["MihomoKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        .target(
            name: "AppCore",
            dependencies: [
                .product(name: "Yams", package: "Yams"),
            ],
            path: "Packages/AppCore/Sources"
        ),
        .target(
            name: "TunnelCore",
            dependencies: ["AppCore"],
            path: "Packages/TunnelCore/Sources"
        ),
        .target(
            name: "MihomoKit",
            dependencies: ["AppCore"],
            path: "Packages/MihomoKit/Sources"
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore"],
            path: "Tests/AppCoreTests"
        ),
        .testTarget(
            name: "TunnelCoreTests",
            dependencies: ["TunnelCore"],
            path: "Tests/TunnelCoreTests"
        ),
        .testTarget(
            name: "MihomoKitTests",
            dependencies: ["MihomoKit"],
            path: "Tests/MihomoKitTests"
        ),
    ]
)
