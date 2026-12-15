// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "simstream",
    platforms: [.macOS(.v14)],
    targets: [
        // The wire protocol and other logic with no simulator or Apple private API in it.
        .target(name: "SimstreamCore", path: "Sources/SimstreamCore"),
        .executableTarget(
            name: "simstream",
            dependencies: ["SimstreamCore"],
            path: "Sources/simstream",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Network"),
            ]
        ),
        .testTarget(name: "SimstreamCoreTests", dependencies: ["SimstreamCore"], path: "Tests/SimstreamCoreTests"),
    ]
)
