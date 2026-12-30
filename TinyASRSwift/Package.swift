// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TinyASRSwift",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "TinyASRSwift", targets: ["TinyASRSwift"])
    ],
    targets: [
        .binaryTarget(
            name: "CTinyASR",
            path: "Frameworks/CTinyASR.xcframework"
        ),
        .target(
            name: "CTinyASRBridge",
            dependencies: ["CTinyASR"],
            path: "Sources/CTinyASRBridge",
            publicHeadersPath: "include"
        ),
        .target(
            name: "TinyASRSwift",
            dependencies: ["CTinyASR", "CTinyASRBridge"],
            path: "Sources/TinyASRSwift",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        ),
        .testTarget(
            name: "TinyASRSwiftTests",
            dependencies: ["TinyASRSwift"],
            path: "Tests/TinyASRSwiftTests",
            swiftSettings: [
                .swiftLanguageMode(.v6)
            ]
        )
    ]
)
