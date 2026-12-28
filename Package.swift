// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SnapLite",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "SnapLiteCore", targets: ["SnapLiteCore"]),
        .executable(name: "SnapLite", targets: ["SnapLite"])
    ],
    targets: [
        .target(
            name: "SnapLiteCore",
            path: "Sources/SnapLiteCore",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreImage"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        ),
        .executableTarget(
            name: "SnapLite",
            dependencies: ["SnapLiteCore"],
            path: "Sources/SnapLite",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreImage"),
                .linkedFramework("Vision"),
                .linkedFramework("Carbon"),
                .linkedFramework("UniformTypeIdentifiers"),
                .linkedFramework("ImageIO")
            ]
        ),
        .testTarget(
            name: "SnapLiteCoreTests",
            dependencies: ["SnapLiteCore"],
            path: "Tests/SnapLiteCoreTests"
        ),
        .testTarget(
            name: "SnapLiteTests",
            dependencies: ["SnapLite"],
            path: "Tests/SnapLiteTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
