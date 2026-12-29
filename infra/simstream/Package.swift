// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "simstream",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SimEngine", targets: ["SimEngine"]),
    ],
    targets: [
        // The wire protocol and other logic with no simulator or Apple private API in it.
        .target(name: "SimstreamCore", path: "Sources/SimstreamCore"),
        // One booted simulator held open: HID input through dtuhidd, the accessibility tree
        // through AXPTranslator, and the framebuffer. Private APIs, reached at run time.
        .target(
            name: "SimEngine",
            dependencies: ["SimstreamCore"],
            path: "Sources/SimEngine",
            linkerSettings: [
                .linkedFramework("IOSurface"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
            ]
        ),
        .executableTarget(
            name: "simstream",
            dependencies: ["SimstreamCore", "SimEngine"],
            path: "Sources/simstream",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Network"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AppKit"),
            ]
        ),
        .testTarget(name: "SimstreamCoreTests", dependencies: ["SimstreamCore"], path: "Tests/SimstreamCoreTests"),
    ]
)
