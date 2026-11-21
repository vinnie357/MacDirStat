// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "MacDirStat",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "MacDirStatProviders", targets: ["MacDirStatProviders"]),
        .executable(name: "MacDirStat", targets: ["MacDirStat"]),
        .executable(name: "mac-dirstat-cli", targets: ["MacDirStatCLI"]),
    ],
    targets: [
        .target(
            name: "MacDirStatProviders",
            path: "Sources/MacDirStatProviders",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "MacDirStat",
            dependencies: ["MacDirStatProviders"],
            path: "Sources/MacDirStat",
            resources: [
                .copy("AppIcon.icns")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "MacDirStatCLI",
            dependencies: ["MacDirStatProviders"],
            path: "Sources/MacDirStatCLI",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MacDirStatTests",
            dependencies: ["MacDirStat", "MacDirStatProviders"],
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
