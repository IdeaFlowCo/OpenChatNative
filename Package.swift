// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "OpenChatNativeCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "OpenChatNative", targets: ["OpenChatNative"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/socketio/socket.io-client-swift",
            exact: "16.1.1"
        ),
    ],
    targets: [
        .target(
            name: "OpenChatNative",
            dependencies: [
                .product(name: "SocketIO", package: "socket.io-client-swift"),
            ],
            path: "OpenChatNative",
            exclude: ["App", "Features", "Resources", "UI", "Voice"]
        ),
    ]
)
