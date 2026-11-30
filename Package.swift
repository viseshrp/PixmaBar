// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PixmaBar",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "PixmaCore", targets: ["PixmaCore"]),
        .executable(name: "PixmaBar", targets: ["PixmaBar"]),
        .executable(name: "PixmaBarCLI", targets: ["PixmaBarCLI"]),
    ],
    targets: [
        .target(
            name: "PixmaCore",
            path: "Sources/PixmaCore",
            linkerSettings: [
                .linkedFramework("Network"),
                .linkedFramework("Security"),
                .linkedFramework("IOKit"),
                .linkedFramework("PDFKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ImageIO"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .executableTarget(
            name: "PixmaBar",
            dependencies: ["PixmaCore"],
            path: "Sources/PixmaBar",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts"),
                .linkedFramework("PDFKit"),
                .linkedFramework("CoreImage"),
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .executableTarget(
            name: "PixmaBarCLI",
            dependencies: ["PixmaCore"],
            path: "Sources/PixmaBarCLI"
        ),
        .testTarget(
            name: "PixmaCoreTests",
            dependencies: ["PixmaCore"],
            path: "Tests/PixmaCoreTests"
        ),
    ]
)
