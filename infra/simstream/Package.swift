// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "simstream",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "simstream",
            path: "Sources/simstream",
            linkerSettings: [
                .linkedFramework("VideoToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("IOSurface"),
                .linkedFramework("Network"),
            ]
        ),
    ]
)
