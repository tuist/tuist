// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "XCResultNIF",
    platforms: [.macOS(.v14)],
    products: [
        .executable(
            name: "xcresult-worker",
            targets: ["XCResultWorker"]
        ),
        .library(
            name: "XCResultParser",
            targets: ["XCResultParser"]
        ),
    ],
    dependencies: [
        .package(id: "tuist.Path", from: "0.3.8"),
        .package(id: "tuist.FileSystem", .upToNextMajor(from: "0.16.2")),
        .package(id: "kolos65.Mockable", from: "0.3.0"),
    ],
    targets: [
        .target(
            name: "XCResultParser",
            dependencies: [
                .product(name: "Path", package: "tuist.Path"),
                .product(name: "FileSystem", package: "tuist.FileSystem"),
                .product(name: "Mockable", package: "kolos65.Mockable"),
            ],
            swiftSettings: [
                .define("MOCKING", .when(configuration: .debug)),
            ]
        ),
        .executableTarget(
            name: "XCResultWorker",
            dependencies: [
                "XCResultParser",
                .product(name: "Path", package: "tuist.Path"),
            ]
        ),
        .testTarget(
            name: "XCResultParserTests",
            dependencies: [
                "XCResultParser",
            ],
            resources: [.copy("../Fixtures")]
        ),
        .testTarget(
            name: "XCResultWorkerTests",
            dependencies: [
                "XCResultWorker",
                "XCResultParser",
            ]
        ),
    ]
)
