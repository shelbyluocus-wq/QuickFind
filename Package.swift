// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "QuickFind",
    defaultLocalization: "zh-Hans",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "QuickFindCore", targets: ["QuickFindCore"]),
        .executable(name: "QuickFind", targets: ["QuickFind"])
    ],
    targets: [
        .target(
            name: "QuickFindCore",
            path: "Sources/QuickFindCore",
            linkerSettings: [
                .linkedFramework("CoreServices"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "QuickFind",
            dependencies: ["QuickFindCore"],
            path: "Sources/QuickFind",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("QuickLookUI"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .testTarget(
            name: "QuickFindCoreTests",
            dependencies: ["QuickFindCore"],
            path: "Tests/QuickFindCoreTests"
        )
    ]
)
