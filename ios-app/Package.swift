// swift-tools-version:5.9
// Copyright 2026 Stephan Eichmeier (DL4STE)
// SPDX-License-Identifier: Apache-2.0
import PackageDescription

let package = Package(
    name: "OpenBCMKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(name: "OpenBCMKit", targets: ["OpenBCMKit"]),
    ],
    targets: [
        .target(
            name: "OpenBCMKit",
            path: "Sources/OpenBCMKit",
            swiftSettings: [.enableExperimentalFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "OpenBCMKitTests",
            dependencies: ["OpenBCMKit"],
            path: "Tests/OpenBCMKitTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
