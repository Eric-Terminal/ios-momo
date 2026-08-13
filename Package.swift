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
        .library(name: "RuntimeCore", targets: ["RuntimeCore"]),
        .library(name: "TunnelCore", targets: ["TunnelCore"]),
        .library(name: "MihomoKit", targets: ["MihomoKit"]),
        .library(name: "TrafficInspectionCore", targets: ["TrafficInspectionCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", exact: "6.2.2"),
    ],
    targets: [
        .target(
            name: "RuntimeCore",
            path: "Packages/RuntimeCore/Sources"
        ),
        .target(
            name: "JavaScriptCoreLimit",
            path: "Packages/JavaScriptCoreLimit",
            publicHeadersPath: "include",
            linkerSettings: [.linkedFramework("JavaScriptCore")]
        ),
        .target(
            name: "AppCore",
            dependencies: [
                "JavaScriptCoreLimit",
                "RuntimeCore",
                .product(name: "Yams", package: "Yams"),
            ],
            path: "Packages/AppCore/Sources"
        ),
        .target(
            name: "TunnelCore",
            dependencies: ["RuntimeCore"],
            path: "Packages/TunnelCore/Sources"
        ),
        .target(
            name: "MihomoKit",
            dependencies: ["RuntimeCore"],
            path: "Packages/MihomoKit/Sources"
        ),
        .target(
            name: "TrafficInspectionCore",
            path: "Packages/TrafficInspectionCore/Sources",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "RuntimeCore"],
            path: "Tests/AppCoreTests"
        ),
        .testTarget(
            name: "RuntimeCoreTests",
            dependencies: ["RuntimeCore"],
            path: "Tests/RuntimeCoreTests"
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
        .testTarget(
            name: "TrafficInspectionCoreTests",
            dependencies: ["TrafficInspectionCore"],
            path: "Tests/TrafficInspectionCoreTests"
        ),
    ]
)
