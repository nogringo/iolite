// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "IoliteApple",
    platforms: [.iOS(.v15), .macOS(.v12)],
    products: [
        // What the app and its extensions share.
        .library(name: "IoliteShared", targets: ["IoliteShared"]),
        .library(name: "IoliteNotifications", targets: ["IoliteNotifications"]),
    ],
    dependencies: [
        .package(url: "https://github.com/21-DOT-DEV/swift-secp256k1", exact: "0.25.1"),
    ],
    targets: [
        .target(name: "IoliteShared"),
        .target(
            name: "IoliteNotifications",
            dependencies: [
                "IoliteShared",
                .product(name: "P256K", package: "swift-secp256k1"),
            ]
        ),
        .testTarget(
            name: "IoliteNotificationsTests",
            dependencies: ["IoliteNotifications"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "IoliteSharedTests", dependencies: ["IoliteShared"]),
    ]
)
