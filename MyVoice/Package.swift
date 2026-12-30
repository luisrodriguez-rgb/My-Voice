// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MyVoice",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "MyVoiceCore", targets: ["MyVoiceCore"]),
        .executable(name: "MyVoice", targets: ["MyVoiceApp"])
    ],
    dependencies: [
        .package(path: "../TinyASRSwift")
    ],
    targets: [
        .target(
            name: "MyVoiceCore",
            dependencies: [
                .product(name: "TinyASRSwift", package: "TinyASRSwift")
            ],
            path: "Sources/MyVoiceCore",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .executableTarget(
            name: "MyVoiceApp",
            dependencies: [
                "MyVoiceCore",
                .product(name: "TinyASRSwift", package: "TinyASRSwift")
            ],
            path: "Sources/MyVoiceApp",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "MyVoiceCoreTests",
            dependencies: [
                "MyVoiceCore",
                .product(name: "TinyASRSwift", package: "TinyASRSwift")
            ],
            path: "Tests/MyVoiceCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
