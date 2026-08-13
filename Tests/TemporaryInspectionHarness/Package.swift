// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "TemporaryInspectionHarness",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(name: "ClashVergeIOSModules", path: "../.."),
    ],
    targets: [
        .executableTarget(
            name: "TemporaryInspectionHarness",
            dependencies: [
                .product(
                    name: "TrafficInspectionCore",
                    package: "ClashVergeIOSModules"
                ),
            ]
        ),
    ]
)
