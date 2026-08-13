// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NewEriduDamageCalculator",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DamageCalculator", targets: ["DamageCalculator"]),
        .executable(name: "new-eridu-damage", targets: ["DamageCalculatorCLI"]),
    ],
    targets: [
        .target(name: "DamageCalculator"),
        .executableTarget(
            name: "DamageCalculatorCLI",
            dependencies: ["DamageCalculator"]
        ),
        .testTarget(
            name: "DamageCalculatorTests",
            dependencies: ["DamageCalculator"]
        ),
    ]
)
