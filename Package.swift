// swift-tools-version: 6.1

@preconcurrency import PackageDescription

let swiftToolsSupportDependency: Target.Dependency = .product(
    name: "SwiftToolsSupport-auto", package: "swiftlang.swift-tools-support-core"
)
let pathDependency: Target.Dependency = .product(name: "Path", package: "tuist.Path")
let loggingDependency: Target.Dependency = .product(name: "Logging", package: "apple.swift-log")
let argumentParserDependency: Target.Dependency = .product(
    name: "ArgumentParser", package: "apple.swift-argument-parser"
)
let fileSystemDependency: Target.Dependency = .product(name: "FileSystem", package: "tuist.FileSystem")
let processDependency: Target.Dependency = "TuistProcess"
let xcodeGraphDependency: Target.Dependency = "XcodeGraph"
let xcodeMetadataDependency: Target.Dependency = "XcodeMetadata"
let xcodeGraphMapperDependency: Target.Dependency = "XcodeGraphMapper"
let xcodeProjDependency: Target.Dependency = .product(name: "XcodeProj", package: "tuist.XcodeProj")
let mockableDependency: Target.Dependency = .product(name: "Mockable", package: "kolos65.Mockable")
#if os(Windows)
let archiveDependency: Target.Dependency = "TuistWindowsArchive"
let coverageCompressionDependency: Target.Dependency = "CWindowsZlib"
let casExclusions = ["AGENTS.md", "Services/CacheProxyJobStore.swift", "Services/XcodeCacheInstallationStore.swift"]
#else
let archiveDependency: Target.Dependency = .product(name: "ZIPFoundation", package: "tuist.ZIPFoundation")
let coverageCompressionDependency: Target.Dependency = .product(
    name: "ZIPFoundation", package: "tuist.ZIPFoundation", condition: .when(platforms: [.linux])
)
let casExclusions = ["AGENTS.md"]
#endif
let stencilDependency: Target.Dependency = .product(name: "Stencil", package: "stencilproject.Stencil")
let graphVizDependency: Target.Dependency = .product(name: "GraphViz", package: "tuist.GraphViz")
let differenceDependency: Target.Dependency = .product(name: "Difference", package: "krzysztofzablocki.Difference")
let anyCodableDependency: Target.Dependency = .product(name: "AnyCodable", package: "flight-school.AnyCodable")
let tomlDecoderDependency: Target.Dependency = .product(name: "TOMLDecoder", package: "dduan.TOMLDecoder")
let algorithmsDependency: Target.Dependency = .product(name: "Algorithms", package: "apple.swift-algorithms")
let subprocessDependency: Target.Dependency = .product(name: "Subprocess", package: "swiftlang.swift-subprocess")
let systemPackageDependency: Target.Dependency = .product(name: "SystemPackage", package: "apple.swift-system")
let swifterPMCoreDependency: Target.Dependency = "SwifterPMCore"
let rosalindDependency: Target.Dependency = .target(
    name: "Rosalind",
    condition: .when(platforms: [.macOS, .linux, .windows])
)

// MARK: - Targets

// Cross-platform dependency arrays with macOS-only additions
var tuistDependencies: [Target.Dependency] = [
    "TuistConstants",
    "TuistConfigLoader",
    "TuistEnvironment",
    "TuistLogging",
    "TuistNooraExtension",
    "TuistAlert",
    .product(name: "Noora", package: "tuist.Noora"),
    .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
    "TuistAuthCommand",
    "TuistCacheCommand",
    "TuistCargoCommand",
    "TuistBazelCommand",
    "TuistVersionCommand",
    "TuistAccountCommand",
    "TuistProjectCommand",
    "TuistOrganizationCommand",
    "TuistBundleCommand",
    "TuistRegistryCommand",
    "TuistBuildCommand",
    "TuistGenerateCommand",
    "TuistTestCommand",
    "TuistInitCommand",
    "TuistShareCommand",
    "TuistRunCommand",
    "TuistRunnerCommand",
    "TuistSandboxCommand",
    "TuistSnapshotsCommand",
    "TuistCoverageCommand",
    "TuistInspectCommand",
    argumentParserDependency,
    "TuistServer",
    pathDependency,
    fileSystemDependency,
    swiftToolsSupportDependency,
]
#if os(Linux) || os(Windows)
let tuistCargoCacheDependency: Target.Dependency = "TuistCoreCache"
#else
let tuistCargoCacheDependency: Target.Dependency = "TuistCore"
#endif
var tuistCargoCommandDependencies: [Target.Dependency] = [
    "TuistCAS",
    "TuistCoverageMapping",
    tuistCargoCacheDependency,
    "TuistREAPI",
    "TuistHTTP",
    .product(name: "Crypto", package: "apple.swift-crypto"),
    processDependency,
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    tomlDecoderDependency,
    "TuistAlert",
    "TuistConfigLoader",
    "TuistEnvironment",
    "TuistServer",
    "TuistCI",
    "TuistGit",
]
var tuistBazelCommandDependencies: [Target.Dependency] = [
    processDependency,
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    "TuistEnvironment",
    "TuistNooraExtension",
    .product(name: "Noora", package: "tuist.Noora"),
    "TuistServer",
    "TuistEnvKey",
    "TuistCAS",
    "TuistREAPI",
    "TuistHTTP",
    "TuistAlert",
    "TuistConfigLoader",
    "TuistSupport",
]

var tuistCacheCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistNooraExtension",
    .product(name: "Noora", package: "tuist.Noora"),
    "TuistServer",
    "TuistEnvKey",
    "TuistCAS",
    "TuistEncodable",
    "TuistHTTP",
    "TuistAlert",
    "TuistConfig",
    "TuistConfigLoader",
]
var tuistAuthCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistOIDC",
    "TuistUserInputReader",
    "TuistConfigLoader",
]
var tuistServerDependencies: [Target.Dependency] = [
    "TuistAndroid",
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistHTTP",
    "TuistOIDC",
    "TuistThreadSafe",
    "TuistOpener",
    "TuistUniqueIDGenerator",
    "TuistSupport",
    "TuistSimulator",
    "TuistGit",
    "TuistAlert",
    fileSystemDependency,
    mockableDependency,
    pathDependency,
    swiftToolsSupportDependency,
    .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
    .product(name: "HTTPTypes", package: "apple.swift-http-types"),
    .product(name: "KeychainAccess", package: "kishikawakatsumi.KeychainAccess", condition: .when(platforms: [.macOS])),
    rosalindDependency,
    .product(name: "Crypto", package: "apple.swift-crypto"),
]
var tuistHTTPDependencies: [Target.Dependency] = [
    .product(name: "Crypto", package: "apple.swift-crypto"),
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistAlert",
    pathDependency,
    mockableDependency,
    fileSystemDependency,
    .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
    .product(name: "HTTPTypes", package: "apple.swift-http-types"),
]
var tuistCASDependencies: [Target.Dependency] = [
    fileSystemDependency,
    pathDependency,
    swiftToolsSupportDependency,
    "TuistServer",
    "TuistHTTP",
    "TuistEnvironment",
    "TuistLogging",
    mockableDependency,
]
var tuistREAPIDependencies: [Target.Dependency] = [
    .product(name: "Crypto", package: "apple.swift-crypto"),
    fileSystemDependency,
    .product(name: "libzstd", package: "facebook.zstd"),
    pathDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistHTTP",
    "TuistLogging",
    .product(name: "GRPCCore", package: "grpc.grpc-swift-2"),
    .product(name: "GRPCProtobuf", package: "grpc.grpc-swift-protobuf"),
    .product(name: "SwiftProtobuf", package: "apple.swift-protobuf"),
    mockableDependency,
]
#if os(Windows)
tuistREAPIDependencies.append("CTuistREAPI")
#else
tuistREAPIDependencies += [
    .product(name: "NIOCore", package: "apple.swift-nio"),
    .product(name: "NIOSSL", package: "apple.swift-nio-ssl"),
    .product(name: "GRPCNIOTransportHTTP2", package: "grpc.grpc-swift-nio-transport"),
]
#endif
var tuistAccountCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistAlert",
    "TuistNooraExtension",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistProjectCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistAlert",
    "TuistConfigLoader",
    "TuistEncodable",
    "TuistOpener",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistOrganizationCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistConfigLoader",
    "TuistEncodable",
    "TuistOpener",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistBundleCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistNooraExtension",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
    .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
]
var tuistRegistryCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistAlert",
    "TuistNooraExtension",
    "TuistHTTP",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistBuildCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistNooraExtension",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistGenerateCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistNooraExtension",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistTestCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistNooraExtension",
    "TuistConfigLoader",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistInitCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    fileSystemDependency,
    mockableDependency,
    processDependency,
    "TuistConstants",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistServer",
    "TuistAuthCommand",
    "TuistBazelCommand",
    "TuistAlert",
    "TuistNooraExtension",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistConfigLoaderDependencies: [Target.Dependency] = [
    pathDependency,
    fileSystemDependency,
    mockableDependency,
    "TuistConfig",
    "TuistConstants",
    "TuistHTTP",
    "TuistRootDirectoryLocator",
    tomlDecoderDependency,
]
var tuistConfigLoaderTestDependencies: [Target.Dependency] = [
    "TuistConfigLoader",
    "TuistConfig",
    "TuistConstants",
    "TuistHTTP",
    "TuistRootDirectoryLocator",
    pathDependency,
    fileSystemDependency,
    .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
    .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
    mockableDependency,
]
var tuistShareCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    processDependency,
    mockableDependency,
    loggingDependency,
    "TuistServer",
    "TuistEnvironment",
    "TuistConstants",
    "TuistLogging",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistNooraExtension",
    "TuistSupport",
    "TuistGit",
    "TuistAlert",
    "TuistEncodable",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistRunCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    processDependency,
    mockableDependency,
    loggingDependency,
    swiftToolsSupportDependency,
    "TuistAndroid",
    "TuistServer",
    "TuistEnvironment",
    "TuistConstants",
    "TuistLogging",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistNooraExtension",
    "TuistSupport",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistRunnerCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    "TuistServer",
    "TuistEnvironment",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistHTTP",
    "TuistNooraExtension",
    .product(name: "Noora", package: "tuist.Noora"),
]
var tuistSandboxCommandDependencies: [Target.Dependency] = [
    argumentParserDependency,
    pathDependency,
    "TuistProcess",
    "TuistServer",
    "TuistEnvironment",
    "TuistConfigLoader",
    "TuistHTTP",
    "TuistNooraExtension",
    .product(name: "Noora", package: "tuist.Noora"),
    // SandboxWebSocket's Linux client.
    .product(name: "NIOCore", package: "apple.swift-nio", condition: .when(platforms: [.linux])),
    .product(name: "NIOPosix", package: "apple.swift-nio", condition: .when(platforms: [.linux])),
    .product(name: "NIOWebSocket", package: "apple.swift-nio", condition: .when(platforms: [.linux])),
    .product(name: "NIOSSL", package: "apple.swift-nio-ssl", condition: .when(platforms: [.linux])),
    .product(name: "Crypto", package: "apple.swift-crypto", condition: .when(platforms: [.linux])),
]
var tuistSnapshotsCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    mockableDependency,
    .product(name: "Crypto", package: "apple.swift-crypto"),
    .product(name: "Noora", package: "tuist.Noora"),
    "TuistServer",
    "TuistEnvironment",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistNooraExtension",
    "TuistSupport",
    "TuistGit",
    "TuistAlert",
]
var tuistCoverageCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    mockableDependency,
    .product(name: "Noora", package: "tuist.Noora"),
    "TuistServer",
    "TuistEnvironment",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistNooraExtension",
    "TuistSupport",
    "TuistGit",
    "TuistAlert",
]
var tuistInspectCommandDependencies: [Target.Dependency] = [
    pathDependency,
    argumentParserDependency,
    fileSystemDependency,
    mockableDependency,
    loggingDependency,
    "TuistServer",
    "TuistEnvironment",
    "TuistLogging",
    "TuistEnvKey",
    "TuistConfigLoader",
    "TuistNooraExtension",
    "TuistSupport",
    "TuistGit",
    "TuistAlert",
    "TuistEncodable",
    .product(name: "Noora", package: "tuist.Noora"),
    rosalindDependency,
]
#if os(macOS)
tuistDependencies.append(contentsOf: [
    "TuistKit", "TuistCore", "TuistLoader", "TuistSupport", "TuistExtension", "TuistHAR",
])
tuistCacheCommandDependencies.append(contentsOf: ["TuistLoader", "TuistSupport", "TuistExtension"])
tuistAuthCommandDependencies.append(contentsOf: ["TuistLoader", "TuistSupport"])
tuistServerDependencies.append(contentsOf: [
    "TuistCore", "TuistProcess", "TuistCI",
    "TuistAutomation", "TuistXCActivityLog",
    "TuistXCResultService",
    .target(name: "TuistAppleArchiver", condition: .when(platforms: [.macOS])),
    xcodeGraphDependency,
])
tuistHTTPDependencies.append(contentsOf: ["TuistSupport", "TuistHAR"])
tuistConfigLoaderDependencies.append(contentsOf: [
    "TuistLoader", "TuistCore", "TuistAlert", "TuistSupport",
    "ProjectDescription",
])
tuistConfigLoaderTestDependencies.append(contentsOf: [
    "TuistLoader", "TuistTesting",
    "TuistSupport", "ProjectDescription",
])
tuistRegistryCommandDependencies.append(contentsOf: [
    "TuistLoader", "TuistSupport",
])
tuistBuildCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistSupport", "TuistExtension", "TuistServer",
    xcodeGraphDependency,
])
tuistGenerateCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistAlert", "TuistConfig", "TuistCore",
    "TuistExtension", "TuistServer", "TuistSupport",
])
tuistTestCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistBuildCommand", "TuistCore", "TuistSnapshotsCommand",
    "TuistExtension", "TuistServer", "TuistSupport",
])
tuistInitCommandDependencies.append(contentsOf: [
    "TuistCore", "TuistLoader", "TuistScaffold", "TuistSupport",
    "ProjectDescription",
    xcodeGraphDependency,
])
tuistShareCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistAutomation", "TuistCore", "TuistLoader",
    "TuistSimulator", "TuistUserInputReader", "TuistExtension", "TuistXcodeBuildProducts",
    xcodeGraphDependency,
])
tuistRunCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistAutomation", "TuistCore", "TuistLoader",
    "TuistSimulator", "TuistXcodeBuildProducts",
    xcodeGraphDependency,
])
tuistInspectCommandDependencies.append(contentsOf: [
    "TuistKit", "TuistCore", "TuistLoader", "TuistAutomation",
    "TuistXCActivityLog", "TuistXcodeProjectOrWorkspacePathLocator",
    "TuistXCResultService", "TuistCI", "TuistProcess", "TuistConfig", "TuistXcodeBuildProducts",
    "TuistRootDirectoryLocator", "TuistMachineMetrics", "TuistCASAnalytics",
    xcodeGraphDependency,
])
#endif
#if os(Linux) || os(Windows)
tuistDependencies.append("TuistDumpCommand")
#endif

var targets: [Target] = [
    // MARK: Cross-platform targets
    .executableTarget(
        name: "tuist",
        dependencies: tuistDependencies,
        path: "cli/Sources/tuist",
        exclude: ["AGENTS.md"]
    ),
    .executableTarget(
        name: "swifterpm",
        dependencies: [
            "SwifterPMCore",
        ],
        path: "swifterpm/Sources/swifterpmCLI",
        swiftSettings: [
            .swiftLanguageMode(.v6),
        ]
    ),
    .target(
        name: "SwifterPMCore",
        dependencies: [
            argumentParserDependency,
            .product(name: "Crypto", package: "apple.swift-crypto", condition: .when(platforms: [.linux, .windows])),
            subprocessDependency,
            fileSystemDependency,
            pathDependency,
        ],
        path: "swifterpm/Sources/swifterpm",
        swiftSettings: [
            .swiftLanguageMode(.v6),
        ]
    ),
    .target(
        name: "TuistConstants",
        path: "cli/Sources/TuistConstants"
    ),
    .target(
        name: "XcodeGraph",
        dependencies: [
            anyCodableDependency,
            pathDependency,
        ],
        path: "cli/Sources/XcodeGraph/Sources/XcodeGraph",
        swiftSettings: [
            .enableExperimentalFeature("StrictConcurrency"),
        ]
    ),
    .target(
        name: "XcodeMetadata",
        dependencies: [
            fileSystemDependency,
            mockableDependency,
            .product(name: "MachOKitC", package: "p-x9.MachOKit"),
            "XcodeGraph",
        ],
        path: "cli/Sources/XcodeGraph/Sources/XcodeMetadata",
        swiftSettings: [
            .enableExperimentalFeature("StrictConcurrency"),
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "XcodeGraphMapper",
        dependencies: [
            "XcodeGraph",
            "XcodeMetadata",
            subprocessDependency,
            fileSystemDependency,
            pathDependency,
            xcodeProjDependency,
        ],
        path: "cli/Sources/XcodeGraph/Sources/XcodeGraphMapper",
        swiftSettings: [
            .enableExperimentalFeature("StrictConcurrency"),
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "Rosalind",
        dependencies: [
            .product(name: "Crypto", package: "apple.swift-crypto"),
            pathDependency,
            fileSystemDependency,
            processDependency,
            .product(name: "MachOKit", package: "p-x9.MachOKit", condition: .when(platforms: [.macOS])),
            .product(name: "SwiftProtobuf", package: "apple.swift-protobuf"),
            loggingDependency,
            archiveDependency,
            mockableDependency,
        ],
        path: "cli/Sources/Rosalind",
        swiftSettings: [
            .enableExperimentalFeature("StrictConcurrency"),
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .testTarget(
        name: "RosalindTests",
        dependencies: [
            "TuistTestSupport",
            "Rosalind",
            mockableDependency,
            .product(name: "SnapshotTesting", package: "pointfreeco.swift-snapshot-testing"),
            processDependency,
            fileSystemDependency,
            pathDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/RosalindTests"
    ),
    .target(
        name: "TuistEnvironment",
        dependencies: [
            pathDependency,
            fileSystemDependency,
            mockableDependency,
        ],
        path: "cli/Sources/TuistEnvironment",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistEnvironmentTesting",
        dependencies: [
            pathDependency,
            fileSystemDependency,
            "TuistEnvironment",
        ],
        path: "cli/Sources/TuistEnvironmentTesting"
    ),
    .target(
        name: "TuistLogging",
        dependencies: [
            loggingDependency,
            pathDependency,
            fileSystemDependency,
            "TuistConstants",
            "TuistEnvironment",
            "TuistAlert",
            .product(name: "LoggingOSLog", package: "chrisaljoudi.swift-log-oslog", condition: .when(platforms: [.macOS])),
        ],
        path: "cli/Sources/TuistLogging"
    ),
    .target(
        name: "TuistUserInputReader",
        dependencies: [
            loggingDependency,
            mockableDependency,
            "TuistLogging",
        ],
        path: "cli/Sources/TuistUserInputReader",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistNooraExtension",
        dependencies: [
            .product(name: "Noora", package: "tuist.Noora"),
        ],
        path: "cli/Sources/TuistNooraExtension"
    ),
    .target(
        name: "TuistThreadSafe",
        dependencies: [],
        path: "cli/Sources/TuistThreadSafe"
    ),
    .target(
        name: "TuistMacOSSDK",
        dependencies: [
            mockableDependency,
            processDependency,
            "TuistThreadSafe",
        ],
        path: "cli/Sources/TuistMacOSSDK",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistEncodable",
        dependencies: [
            swiftToolsSupportDependency,
        ],
        path: "cli/Sources/TuistEncodable"
    ),
    .target(
        name: "TuistGit",
        dependencies: [
            processDependency,
            "TuistSupport",
            fileSystemDependency,
            swiftToolsSupportDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistGit",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistAlert",
        dependencies: [
            .product(name: "Noora", package: "tuist.Noora"),
            .product(name: "OrderedSet", package: "frazer-rbsn.OrderedSet"),
            "TuistNooraExtension",
            "TuistThreadSafe",
        ],
        path: "cli/Sources/TuistAlert"
    ),
    .target(
        name: "TuistOpener",
        dependencies: [
            pathDependency,
            fileSystemDependency,
            mockableDependency,
            "TuistLogging",
        ],
        path: "cli/Sources/TuistOpener",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCoverageMapping",
        dependencies: [
            .product(name: "Crypto", package: "apple.swift-crypto", condition: .when(platforms: [.linux, .windows])),
            coverageCompressionDependency,
        ],
        path: "cli/Sources/TuistCoverageMapping"
    ),
    .target(
        name: "TuistUniqueIDGenerator",
        dependencies: [
            mockableDependency,
        ],
        path: "cli/Sources/TuistUniqueIDGenerator",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistEnvKey",
        dependencies: [
            argumentParserDependency,
            "TuistEnvironment",
        ],
        path: "cli/Sources/TuistEnvKey"
    ),
    .target(
        name: "TuistCacheCommand",
        dependencies: tuistCacheCommandDependencies,
        path: "cli/Sources/TuistCacheCommand"
    ),
    .target(
        name: "TuistCI",
        dependencies: [
            "TuistEnvironment",
            "TuistSupport",
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistCI",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCargoCommand",
        dependencies: tuistCargoCommandDependencies,
        path: "cli/Sources/TuistCargoCommand",
        exclude: ["AGENTS.md"]
    ),
    .target(
        name: "TuistBazelCommand",
        dependencies: tuistBazelCommandDependencies,
        path: "cli/Sources/TuistBazelCommand"
    ),
    .target(
        name: "TuistAuthCommand",
        dependencies: tuistAuthCommandDependencies,
        path: "cli/Sources/TuistAuthCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistVersionCommand",
        dependencies: [
            argumentParserDependency,
            .product(name: "Noora", package: "tuist.Noora"),
            "TuistConstants",
            "TuistNooraExtension",
        ],
        path: "cli/Sources/TuistVersionCommand"
    ),
    .target(
        name: "TuistAccountCommand",
        dependencies: tuistAccountCommandDependencies,
        path: "cli/Sources/TuistAccountCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistProjectCommand",
        dependencies: tuistProjectCommandDependencies,
        path: "cli/Sources/TuistProjectCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistOrganizationCommand",
        dependencies: tuistOrganizationCommandDependencies,
        path: "cli/Sources/TuistOrganizationCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistBundleCommand",
        dependencies: tuistBundleCommandDependencies,
        path: "cli/Sources/TuistBundleCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistRegistryCommand",
        dependencies: tuistRegistryCommandDependencies,
        path: "cli/Sources/TuistRegistryCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistBuildCommand",
        dependencies: tuistBuildCommandDependencies,
        path: "cli/Sources/TuistBuildCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistGenerateCommand",
        dependencies: tuistGenerateCommandDependencies,
        path: "cli/Sources/TuistGenerateCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistTestCommand",
        dependencies: tuistTestCommandDependencies,
        path: "cli/Sources/TuistTestCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistInitCommand",
        dependencies: tuistInitCommandDependencies,
        path: "cli/Sources/TuistInitCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistServer",
        dependencies: tuistServerDependencies,
        path: "cli/Sources/TuistServer",
        exclude: ["OpenAPI/server.yml", "AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistOIDC",
        dependencies: [
            "TuistHTTP",
            "TuistConstants",
            "TuistEnvironment",
            "TuistLogging",
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistOIDC",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistHTTP",
        dependencies: tuistHTTPDependencies,
        path: "cli/Sources/TuistHTTP",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCAS",
        dependencies: tuistCASDependencies,
        path: "cli/Sources/TuistCAS",
        exclude: casExclusions,
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistREAPI",
        dependencies: tuistREAPIDependencies,
        path: "cli/Sources/TuistREAPI",
        exclude: ["capabilities.proto", "cache.proto", "bytestream.proto", "AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistConfig",
        dependencies: [
            pathDependency,
            swiftToolsSupportDependency,
            "TuistConstants",
        ],
        path: "cli/Sources/TuistConfig"
    ),
    .target(
        name: "TuistRootDirectoryLocator",
        dependencies: [
            "TuistConstants",
            "TuistLogging",
            "TuistThreadSafe",
            fileSystemDependency,
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistRootDirectoryLocator",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistConfigLoader",
        dependencies: tuistConfigLoaderDependencies,
        path: "cli/Sources/TuistConfigLoader",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistNooraTesting",
        dependencies: [
            .product(name: "Noora", package: "tuist.Noora"),
            loggingDependency,
            "TuistAlert",
            "TuistLogging",
            "TuistLoggerTesting",
        ],
        path: "cli/Sources/TuistNooraTesting"
    ),
    .target(
        name: "TuistLoggerTesting",
        dependencies: [
            "TuistLogging",
            "TuistEnvironment",
            loggingDependency,
        ],
        path: "cli/Sources/TuistLoggerTesting"
    ),
    .target(
        name: "TuistAndroid",
        dependencies: [
            pathDependency,
            mockableDependency,
            fileSystemDependency,
            processDependency,
            "TuistLogging",
            "TuistEnvironment",
        ],
        path: "cli/Sources/TuistAndroid",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistShareCommand",
        dependencies: tuistShareCommandDependencies,
        path: "cli/Sources/TuistShareCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistRunCommand",
        dependencies: tuistRunCommandDependencies,
        path: "cli/Sources/TuistRunCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistRunnerCommand",
        dependencies: tuistRunnerCommandDependencies,
        path: "cli/Sources/TuistRunnerCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistSandboxCommand",
        dependencies: tuistSandboxCommandDependencies,
        path: "cli/Sources/TuistSandboxCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistSnapshotsCommand",
        dependencies: tuistSnapshotsCommandDependencies,
        path: "cli/Sources/TuistSnapshotsCommand",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCoverageCommand",
        dependencies: tuistCoverageCommandDependencies,
        path: "cli/Sources/TuistCoverageCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistInspectCommand",
        dependencies: tuistInspectCommandDependencies,
        path: "cli/Sources/TuistInspectCommand",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistSupport",
        dependencies: [
            pathDependency,
            loggingDependency,
            swiftToolsSupportDependency,
            archiveDependency,
            mockableDependency,
            fileSystemDependency,
            processDependency,
            swifterPMCoreDependency,
            "TuistConstants",
            "TuistLogging",
            "TuistEnvironment",
            "TuistNooraExtension",
            "TuistAlert",
            "TuistThreadSafe",
            "TuistUserInputReader",
            .target(name: "TuistMachineMetrics", condition: .when(platforms: [.macOS])),
            .product(name: "Noora", package: "tuist.Noora"),
            .product(name: "Crypto", package: "apple.swift-crypto"),
        ],
        path: "cli/Sources/TuistSupport",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistTestSupport",
        dependencies: [
            pathDependency,
            .product(name: "SnapshotTesting", package: "pointfreeco.swift-snapshot-testing"),
        ],
        path: "cli/Sources/TuistTestSupport",
        exclude: ["AGENTS.md"],
        linkerSettings: [.linkedFramework("XCTest", .when(platforms: [.macOS]))]
    ),
    .testTarget(
        name: "TuistTestSupportTests",
        dependencies: [
            "TuistTestSupport",
            pathDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistTestSupportTests"
    ),
    .target(
        name: "TuistTesting",
        dependencies: [
            "TuistTestSupport",
            processDependency,
            "TuistSupport",
            "TuistMacOSSDK",
            "TuistXcodeBuildProducts",
            .target(name: "TuistServer", condition: .when(platforms: [.macOS])),
            .target(name: "TuistHTTP", condition: .when(platforms: [.macOS])),
            "TuistAlert",
            "TuistNooraTesting",
            "TuistLoggerTesting",
            "TuistEnvironmentTesting",
            pathDependency,
            differenceDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            argumentParserDependency,
        ],
        path: "cli/Sources/TuistTesting",
        linkerSettings: [.linkedFramework("XCTest", .when(platforms: [.macOS]))]
    ),
    // MARK: Cross-platform test targets
    .testTarget(
        name: "TuistConfigLoaderTests",
        dependencies: tuistConfigLoaderTestDependencies,
        path: "cli/Tests/TuistConfigLoaderTests"
    ),
    .testTarget(
        name: "TuistCASTests",
        dependencies: [
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            "TuistCAS",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistProcess",
            "TuistServer",
            "TuistTesting",
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistCASTests"
    ),
    .testTarget(
        name: "TuistProcessTests",
        dependencies: [
            "TuistProcess",
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistProcessTests"
    ),
    .testTarget(
        name: "TuistOIDCTests",
        dependencies: [
            "TuistOIDC",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistOIDCTests"
    ),
    .testTarget(
        name: "TuistREAPITests",
        dependencies: [
            "TuistREAPI",
            "TuistHTTP",
            "TuistEnvironment",
            "TuistTestSupport",
            fileSystemDependency,
            pathDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            .product(name: "NIOSSL", package: "apple.swift-nio-ssl"),
            .product(name: "NIOCore", package: "apple.swift-nio"),
            .product(name: "NIOPosix", package: "apple.swift-nio"),
            .product(name: "NIOTLS", package: "apple.swift-nio"),
            "TuistEnvironmentTesting",
            .product(name: "GRPCCore", package: "grpc.grpc-swift-2"),
            .product(name: "GRPCNIOTransportHTTP2", package: "grpc.grpc-swift-nio-transport"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistREAPITests"
    ),
    .testTarget(
        name: "TuistHTTPTests",
        dependencies: [
            "TuistHTTP",
            "TuistTestSupport",
            .product(name: "NIOCore", package: "apple.swift-nio"),
            .product(name: "NIOPosix", package: "apple.swift-nio"),
            .product(name: "NIOSSL", package: "apple.swift-nio-ssl"),
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            fileSystemDependency,
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistHTTPTests"
    ),
    .testTarget(
        name: "TuistLoggingTests",
        dependencies: [
            "TuistLogging",
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistLoggingTests"
    ),
    .testTarget(
        name: "TuistUserInputReaderTests",
        dependencies: [
            "TuistUserInputReader",
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistUserInputReaderTests"
    ),
    .testTarget(
        name: "TuistAuthCommandTests",
        dependencies: [
            "TuistAuthCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistOIDC",
            "TuistTesting",
            "TuistUserInputReader",
            pathDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistAuthCommandTests"
    ),
    .testTarget(
        name: "TuistAccountCommandTests",
        dependencies: [
            "TuistAccountCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            mockableDependency,
        ],
        path: "cli/Tests/TuistAccountCommandTests"
    ),
    .testTarget(
        name: "TuistProjectCommandTests",
        dependencies: [
            "TuistProjectCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            mockableDependency,
        ],
        path: "cli/Tests/TuistProjectCommandTests"
    ),
    .testTarget(
        name: "TuistOrganizationCommandTests",
        dependencies: [
            "TuistOrganizationCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            mockableDependency,
        ],
        path: "cli/Tests/TuistOrganizationCommandTests"
    ),
    .testTarget(
        name: "TuistBundleCommandTests",
        dependencies: [
            "TuistBundleCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            mockableDependency,
        ],
        path: "cli/Tests/TuistBundleCommandTests"
    ),
    .testTarget(
        name: "TuistRegistryCommandTests",
        dependencies: [
            "TuistRegistryCommand",
            "TuistServer",
            "TuistConfigLoader",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            "TuistTesting",
            mockableDependency,
        ],
        path: "cli/Tests/TuistRegistryCommandTests"
    ),
    .testTarget(
        name: "TuistBuildCommandTests",
        dependencies: [
            "TuistBuildCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistBuildCommandTests"
    ),
    .testTarget(
        name: "TuistTestCommandTests",
        dependencies: [
            "TuistTestCommand",
            "TuistServer",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistTestCommandTests"
    ),
    .testTarget(
        name: "TuistRunnerCommandTests",
        dependencies: [
            "TuistRunnerCommand",
            "TuistConfig",
            "TuistConfigLoader",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistHTTP",
            "TuistNooraTesting",
            "TuistServer",
            argumentParserDependency,
            mockableDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistRunnerCommandTests"
    ),
    .testTarget(
        name: "TuistSandboxCommandTests",
        dependencies: [
            "TuistSandboxCommand",
            "TuistConfig",
            "TuistConfigLoader",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistHTTP",
            "TuistNooraTesting",
            "TuistServer",
            argumentParserDependency,
            mockableDependency,
            .product(name: "Crypto", package: "apple.swift-crypto", condition: .when(platforms: [.linux, .windows])),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistSandboxCommandTests"
    ),
    .testTarget(
        name: "TuistSnapshotsCommandTests",
        dependencies: [
            "TuistSnapshotsCommand",
            "TuistConfig",
            "TuistConfigLoader",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistGit",
            "TuistNooraTesting",
            "TuistServer",
            pathDependency,
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistSnapshotsCommandTests"
    ),
    .testTarget(
        name: "TuistCoverageCommandTests",
        dependencies: [
            "TuistCoverageCommand",
            "TuistAlert",
            "TuistConfig",
            "TuistConfigLoader",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistGit",
            "TuistNooraExtension",
            "TuistNooraTesting",
            "TuistServer",
            "TuistTesting",
            argumentParserDependency,
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistCoverageCommandTests"
    ),
    .testTarget(
        name: "TuistInitCommandTests",
        dependencies: [
            "TuistInitCommand",
            "TuistServer",
            "TuistAuthCommand",
            "TuistConstants",
            "TuistEnvironmentTesting",
            "TuistNooraTesting",
            "TuistSupport",
            "TuistTesting",
            pathDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            processDependency,
            mockableDependency,
            .product(name: "Noora", package: "tuist.Noora"),
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistInitCommandTests"
    ),
    .testTarget(
        name: "TuistAndroidTests",
        dependencies: [
            "TuistAndroid",
            "TuistEnvironment",
            pathDependency,
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            processDependency,
            mockableDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistAndroidTests"
    ),
]

// MARK: - Cross-platform targets (outside macOS gate)

targets.append(contentsOf: [
    .target(
        name: "ProjectDescription",
        dependencies: [],
        path: "cli/Sources/ProjectDescription",
        exclude: ["AGENTS.md"]
    ),
    .target(
        name: "TuistMachineMetrics",
        dependencies: [
            fileSystemDependency,
            swiftToolsSupportDependency,
            "TuistEnvironment",
        ],
        path: "cli/Sources/TuistMachineMetrics",
        exclude: ["AGENTS.md"]
    ),
    .target(
        name: "TuistSimulator",
        dependencies: [
            xcodeGraphDependency,
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistSimulator",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistXcodeBuildProducts",
        dependencies: [
            "TuistEnvironment",
            "TuistSimulator",
            "TuistSupport",
            fileSystemDependency,
            mockableDependency,
            pathDependency,
            xcodeGraphDependency,
            .product(name: "Crypto", package: "apple.swift-crypto"),
        ],
        path: "cli/Sources/TuistXcodeBuildProducts",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
])

#if os(Windows)
targets += [
    .target(
        name: "CTuistREAPI", path: "cli/Sources/CTuistREAPI",
        linkerSettings: [.linkedLibrary("libcurl"), .linkedLibrary("libssl"), .linkedLibrary("libcrypto")]
    ),
    .systemLibrary(name: "CLibZip", path: "cli/Sources/CLibZip"),
    .systemLibrary(name: "CWindowsZlib", path: "cli/Sources/CWindowsZlib"),
    .target(name: "TuistWindowsArchive", dependencies: ["CLibZip"], path: "cli/Sources/TuistWindowsArchive"),
]
#endif

// A separate module keeps canImport(TuistCore) reserved for Xcode-specific functionality.
#if os(Linux) || os(Windows)
targets.append(
    .target(
        name: "TuistCoreCache",
        dependencies: [
            pathDependency,
            fileSystemDependency,
            mockableDependency,
            "TuistEnvironment",
            "TuistSupport",
        ],
        path: "cli/Sources/TuistCore/Cache",
        exclude: [
            "BinaryCacheVariant.swift",
            "CacheItem.swift",
            "FileContentHashing.swift",
            "GenerationMetadataStore.swift",
            "ModuleCacheOutput.swift",
            "TargetContentHashSubhashes.swift",
        ],
        sources: [
            "CacheBudget.swift",
            "CacheCategory.swift",
            "CacheDirectoriesProvider.swift",
            "SupportCachePruner.swift",
        ],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    )
)
// macOS dumps manifests through TuistLoader in TuistKit, which does not build on Linux.
targets.append(contentsOf: [
    .target(
        name: "TuistDumpCommand",
        dependencies: [
            argumentParserDependency,
            fileSystemDependency,
            pathDependency,
            processDependency,
            .product(name: "Crypto", package: "apple.swift-crypto"),
            "ProjectDescription",
            "TuistAlert",
            "TuistConstants",
            "TuistCoreCache",
            "TuistEncodable",
            "TuistEnvironment",
            "TuistEnvKey",
            "TuistLogging",
            "TuistRootDirectoryLocator",
            "TuistSupport",
        ],
        path: "cli/Sources/TuistDumpCommand",
        exclude: [
            "AGENTS.md",
            "ProjectDescription/AGENTS.md",
            "ProjectDescription/ProjectDescription.docc",
        ],
        resources: [.embedInCode("ProjectDescription")]
    ),
    .testTarget(
        name: "TuistDumpCommandTests",
        dependencies: [
            "TuistDumpCommand",
            "TuistEnvironment",
            "TuistEnvironmentTesting",
            "TuistTestSupport",
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            pathDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistDumpCommandTests"
    ),
])
#endif

// MARK: - macOS-only targets

#if os(macOS)

targets.append(contentsOf: [
    .target(
        name: "TuistHAR",
        dependencies: [
            "TuistConstants",
            "TuistLogging",
            pathDependency,
            .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
            .product(name: "HTTPTypes", package: "apple.swift-http-types"),
        ],
        path: "cli/Sources/TuistHAR",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug))
        ]
    ),
    .target(
        name: "TuistAppleArchiver",
        dependencies: [
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistAppleArchiver",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .testTarget(
        name: "TuistAppleArchiverTests",
        dependencies: [
            "TuistAppleArchiver",
            fileSystemDependency,
            .product(name: "FileSystemTesting", package: "tuist.FileSystem"),
            pathDependency,
            .product(name: "TestCoverageAttribution", package: "tuist.TestCoverageAttribution"),
        ],
        path: "cli/Tests/TuistAppleArchiverTests"
    ),
    .executableTarget(
        name: "tuistbenchmark",
        dependencies: [
            argumentParserDependency,
            pathDependency,
            swiftToolsSupportDependency,
            fileSystemDependency,
            "TuistSupport",
        ],
        path: "cli/Sources/tuistbenchmark"
    ),
    .executableTarget(
        name: "tuistfixturegenerator",
        dependencies: [
            argumentParserDependency,
            pathDependency,
            swiftToolsSupportDependency,
            "ProjectDescription",
            "TuistSupport",
        ],
        path: "cli/Sources/tuistfixturegenerator"
    ),
    .target(
        name: "TuistCore",
        dependencies: [
            pathDependency,
            processDependency,
            "TuistConfig",
            "TuistSupport",
            xcodeGraphDependency,
            xcodeProjDependency,
            mockableDependency,
            fileSystemDependency,
            "TuistSimulator",
            xcodeMetadataDependency,
            anyCodableDependency,
        ],
        path: "cli/Sources/TuistCore",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistKit",
        dependencies: [
            "TuistCoverageMapping",
            pathDependency,
            argumentParserDependency,
            mockableDependency,
            fileSystemDependency,
            "TuistConstants",
            "TuistEnvironment",
            "TuistLogging",
            "TuistEnvKey",
            "TuistNooraExtension",
            "TuistServer",
            "TuistOIDC",
            "TuistCacheCommand",
            "TuistAuthCommand",
            "TuistVersionCommand",
            "TuistSnapshotsCommand",
            .product(name: "Noora", package: "tuist.Noora"),
            .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
            "TuistCAS",
            "TuistCASAnalytics",
            "TuistProcess",
            "TuistCore",
            "TuistSupport",
            "TuistGenerator",
            "TuistAutomation",
            "TuistLoader",
            "TuistConfigLoader",
            "TuistHasher",
            "TuistScaffold",
            "TuistDependencies",
            "TuistMigration",
            "TuistPlugin",
            "TuistSimulator",
            "TuistCache",
            "TuistExtension",
            "TuistEncodable",
            "TuistRootDirectoryLocator",
            "TuistXcodeProjectOrWorkspacePathLocator",
            "TuistXCResultService",
            "TuistCI",
            "TuistJobSummary",
            .target(name: "TuistAppleArchiver", condition: .when(platforms: [.macOS])),
            "TuistLaunchctl",
            "TuistMachineMetrics",
            "TuistXcodeBuildProducts",
            "ProjectDescription",
            "ProjectAutomation",
            xcodeProjDependency,
            graphVizDependency,
            xcodeGraphDependency,
            xcodeGraphMapperDependency,
            anyCodableDependency,
            .product(name: "SwiftyJSON", package: "swiftyJSON.SwiftyJSON"),
            "Rosalind",
        ],
        path: "cli/Sources/TuistKit",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "ProjectAutomation",
        path: "cli/Sources/ProjectAutomation"
    ),
    .target(
        name: "TuistExtension",
        dependencies: [
            argumentParserDependency,
            "TuistCache",
            "TuistCore",
            "TuistGenerator",
            "TuistHasher",
            "TuistServer",
            xcodeGraphDependency,
        ],
        path: "cli/Sources/TuistExtension"
    ),
    .target(
        name: "TuistAcceptanceTesting",
        dependencies: [
            "TuistKit",
            "TuistCore",
            "TuistSupport",
            "TuistTesting",
            "TuistAccountCommand",
            "TuistBuildCommand",
            "TuistGenerateCommand",
            "TuistTestCommand",
            "TuistInitCommand",
            "TuistOrganizationCommand",
            "TuistProjectCommand",
            "TuistRegistryCommand",
            "TuistRunCommand",
            "TuistRunnerCommand",
            "TuistShareCommand",
            xcodeProjDependency,
            fileSystemDependency,
            "ProjectDescription",
            xcodeGraphDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistAcceptanceTesting",
        linkerSettings: [.linkedFramework("XCTest")]
    ),
    .target(
        name: "TuistGenerator",
        dependencies: [
            xcodeProjDependency,
            pathDependency,
            processDependency,
            "TuistConfig",
            "TuistCore",
            xcodeGraphDependency,
            "TuistSupport",
            graphVizDependency,
            mockableDependency,
            fileSystemDependency,
            stencilDependency,
            "TuistRootDirectoryLocator",
            "TuistLoader",
            "TuistServer",
            .product(name: "SwiftGenKit", package: "swiftGen.SwiftGen"),
            .product(name: "StencilSwiftKit", package: "swiftGen.StencilSwiftKit"),
        ],
        path: "cli/Sources/TuistGenerator",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistScaffold",
        dependencies: [
            pathDependency,
            "TuistCore",
            xcodeGraphDependency,
            "TuistSupport",
            stencilDependency,
            mockableDependency,
            fileSystemDependency,
            "TuistRootDirectoryLocator",
            .product(name: "StencilSwiftKit", package: "swiftGen.StencilSwiftKit"),
        ],
        path: "cli/Sources/TuistScaffold",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistAutomation",
        dependencies: [
            xcodeProjDependency,
            pathDependency,
            .product(name: "XcbeautifyLib", package: "cpisciotta.xcbeautify"),
            "TuistCore",
            "TuistXcodeBuildProducts",
            xcodeGraphDependency,
            "TuistSupport",
            mockableDependency,
            fileSystemDependency,
            processDependency,
        ],
        path: "cli/Sources/TuistAutomation",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistDependencies",
        dependencies: [
            "ProjectDescription",
            "TuistCore",
            xcodeGraphDependency,
            "TuistSupport",
            "TuistPlugin",
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistDependencies",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistMigration",
        dependencies: [
            "TuistCore",
            xcodeGraphDependency,
            "TuistSupport",
            xcodeProjDependency,
            mockableDependency,
            fileSystemDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistMigration",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistLoader",
        dependencies: [
            xcodeProjDependency,
            pathDependency,
            processDependency,
            "TuistCore",
            xcodeGraphDependency,
            "TuistSupport",
            "TuistMacOSSDK",
            mockableDependency,
            "ProjectDescription",
            fileSystemDependency,
            .product(name: "Glob", package: "tuist.FileSystem"),
            "TuistRootDirectoryLocator",
            "TuistGit",
        ],
        path: "cli/Sources/TuistLoader",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistProcess",
        dependencies: [
            mockableDependency,
            pathDependency,
            subprocessDependency,
            systemPackageDependency,
        ],
        path: "cli/Sources/TuistProcess",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistPlugin",
        dependencies: [
            processDependency,
            xcodeGraphDependency,
            "TuistLoader",
            "TuistCore",
            "TuistSupport",
            "TuistScaffold",
            "TuistHTTP",
            mockableDependency,
            fileSystemDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistPlugin",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistHasher",
        dependencies: [
            processDependency,
            "TuistCore",
            "TuistSupport",
            fileSystemDependency,
            "TuistRootDirectoryLocator",
            pathDependency,
            xcodeGraphDependency,
            mockableDependency,
        ],
        path: "cli/Sources/TuistHasher",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCache",
        dependencies: [
            "TuistAlert",
            "TuistCore",
            "TuistSupport",
            "TuistHTTP",
            "TuistServer",
            fileSystemDependency,
            mockableDependency,
            pathDependency,
            xcodeGraphDependency,
            "TuistHasher",
            .product(name: "Crypto", package: "apple.swift-crypto"),
            .product(name: "OpenAPIRuntime", package: "apple.swift-openapi-runtime"),
            .product(name: "OpenAPIURLSession", package: "apple.swift-openapi-urlsession"),
        ],
        path: "cli/Sources/TuistCache",
        exclude: ["OpenAPI/cache.yml", "AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistXCActivityLog",
        dependencies: [
            "TuistCore",
            "TuistSupport",
            "TuistRootDirectoryLocator",
            "TuistCASAnalytics",
            "TuistGit",
            fileSystemDependency,
            pathDependency,
            .product(name: "Gzip", package: "1024jp.gzipswift"),
            .product(name: "XCLogParser", package: "MobileNativeFoundation.XCLogParser"),
            .product(name: "XCActivityLogParser", package: "xcactivitylog_nif"),
        ],
        path: "cli/Sources/TuistXCActivityLog",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistXCResultService",
        dependencies: [
            "TuistSupport",
            "TuistAlert",
            .product(name: "XCResultParser", package: "XCResultNIF"),
            fileSystemDependency,
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistXCResultService",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistXcodeProjectOrWorkspacePathLocator",
        dependencies: [
            "TuistSupport",
            fileSystemDependency,
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistXcodeProjectOrWorkspacePathLocator",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistCASAnalytics",
        dependencies: [
            "TuistEnvironment",
            pathDependency,
            mockableDependency,
            .product(name: "CASAnalyticsDatabase", package: "xcactivitylog_nif"),
        ],
        path: "cli/Sources/TuistCASAnalytics",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistLaunchctl",
        dependencies: [
            processDependency,
            mockableDependency,
            pathDependency,
            fileSystemDependency,
            "TuistEnvironment",
            "TuistLogging",
        ],
        path: "cli/Sources/TuistLaunchctl",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
    .target(
        name: "TuistJobSummary",
        dependencies: [
            "TuistCore",
            "TuistCI",
            "TuistEnvironment",
            "TuistLogging",
            fileSystemDependency,
            mockableDependency,
            pathDependency,
        ],
        path: "cli/Sources/TuistJobSummary",
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    ),
])
#endif

#if !os(macOS)
targets.append(
    .target(
        name: "TuistProcess",
        dependencies: [
            mockableDependency,
            pathDependency,
            subprocessDependency,
            systemPackageDependency,
        ],
        path: "cli/Sources/TuistProcess",
        exclude: ["AGENTS.md"],
        swiftSettings: [
            .define("MOCKING", .when(configuration: .debug)),
        ]
    )
)
#endif

#if TUIST
    import enum ProjectDescription.Environment
    import struct ProjectDescription.PackageSettings

    let packageSettings = PackageSettings(
        productTypes: [
            "FileSystem": .staticFramework,
            "Noora": .staticFramework,
            "TSCBasic": .staticFramework,
            "TSCUtility": .staticFramework,
            "TSCclibc": .staticFramework,
            "TSCLibc": .staticFramework,
            "ArgumentParser": .staticFramework,
            "Mockable": .staticFramework,
            "Subprocess": .staticFramework,
            "_NIOFileSystem": .staticFramework,
            // Dynamic, so the observer registers when a test bundle loads even when the bundle
            // references nothing in it; a static framework would be dropped by the linker.
            "TestCoverageAttribution": .framework,
            "TestCoverageAttributionObserver": .framework,
        ],
        // The release build (`mise run cli:bundle`) links the executable statically, and the
        // linker only loads the archive members some symbol references. Swift looks up
        // protocol conformances and type descriptors at runtime, so without prelinking each
        // package into one object, the release executable drops them and crashes. Prelinking
        // also replaces the objects' DWARF with a debug map to temporary intermediates, which
        // keeps the cache warm from storing the packages, so it is limited to that build.
        baseSettings: Environment.forceStaticLinking.getBoolean(default: false)
            ? .settings(base: ["GENERATE_MASTER_OBJECT_FILE": "YES"])
            : .settings()
    )
#endif

// MARK: - Products

var products: [Product] = [
    .executable(name: "tuist", targets: ["tuist"]),
    .executable(name: "swifterpm", targets: ["swifterpm"]),
    .library(
        name: "TuistServer",
        targets: ["TuistServer"]
    ),
    .library(
        name: "Rosalind",
        targets: ["Rosalind"]
    ),
    .library(
        name: "TuistOIDC",
        targets: ["TuistOIDC"]
    ),
    .library(
        name: "TuistProcess",
        targets: ["TuistProcess"]
    ),
]

#if os(macOS)
products.append(
    .library(
        name: "ProjectDescription",
        type: .dynamic,
        targets: ["ProjectDescription"]
    )
)
#else
products.append(
    .library(
        name: "ProjectDescription",
        targets: ["ProjectDescription"]
    )
)
#endif

#if os(macOS)
products.append(contentsOf: [
    .executable(name: "tuistbenchmark", targets: ["tuistbenchmark"]),
    .executable(name: "tuistfixturegenerator", targets: ["tuistfixturegenerator"]),
    .library(
        name: "ProjectAutomation",
        type: .dynamic,
        targets: ["ProjectAutomation"]
    ),
    .library(
        name: "ProjectAutomation-auto",
        targets: ["ProjectAutomation"]
    ),
    .library(
        name: "TuistKit",
        targets: ["TuistKit"]
    ),
    .library(
        name: "TuistSupport",
        targets: ["TuistSupport"]
    ),
    .library(
        name: "TuistTesting",
        targets: ["TuistTesting"]
    ),
    .library(
        name: "TuistCore",
        targets: ["TuistCore"]
    ),
    .library(
        name: "TuistXCActivityLog",
        targets: ["TuistXCActivityLog"]
    ),
    .library(
        name: "TuistLoader",
        targets: ["TuistLoader"]
    ),
    .library(
        name: "TuistAutomation",
        targets: ["TuistAutomation"]
    ),
    .library(
        name: "TuistDependencies",
        targets: ["TuistDependencies"]
    ),
    .library(
        name: "TuistAcceptanceTesting",
        targets: ["TuistAcceptanceTesting"]
    ),
    .library(
        name: "TuistHasher",
        targets: ["TuistHasher"]
    ),
    .library(
        name: "TuistCache",
        targets: ["TuistCache"]
    ),
    .library(
        name: "TuistGenerator",
        targets: ["TuistGenerator"]
    ),
])
#endif

let package = Package(
    name: "tuist",
    platforms: [.macOS(.v15)],
    products: products,
    dependencies: [
        .package(id: "apple.swift-argument-parser", from: "1.5.0"),
        // Capped below 1.14 because `apple.swift-log 1.15` introduced a
        // second overload of `Logger`'s level-specific helpers (with a
        // new `error:` parameter). With both signatures accepting a
        // `Logger.Message` positional argument and everything else
        // defaulted, plain call sites like `logger.notice("...")` are
        // ambiguous, and there are ~50 such call sites across the CLI.
        // Lifting the cap wants a follow-up PR that migrates every
        // affected call site rather than getting bundled into a
        // Rosalind/Noora bump.
        .package(id: "apple.swift-log", "1.5.3" ..< "1.14.0"),
        .package(id: "swiftlang.swift-tools-support-core", from: "0.6.1"),
        .package(id: "flight-school.AnyCodable", from: "0.6.7"),
        .package(id: "tuist.ZIPFoundation", from: "0.9.22"),
        .package(id: "kishikawakatsumi.KeychainAccess", from: "4.2.2"),
        .package(id: "stencilproject.Stencil", exact: "0.15.1"),
        .package(id: "tuist.GraphViz", exact: "0.4.2"),
        .package(id: "tuist.XcodeProj", .upToNextMajor(from: "9.17.8")),
        .package(id: "cpisciotta.xcbeautify", from: "3.1.0"),
        .package(id: "krzysztofzablocki.Difference", from: "1.0.2"),
        .package(id: "kolos65.Mockable", .upToNextMajor(from: "0.6.1")),
        .package(
            id: "apple.swift-openapi-runtime", .upToNextMajor(from: "1.5.0")
        ),
        .package(
            id: "apple.swift-http-types", .upToNextMajor(from: "1.3.0")
        ),
        .package(
            id: "apple.swift-openapi-urlsession", .upToNextMajor(from: "1.0.2")
        ),
        .package(id: "tuist.Path", .upToNextMajor(from: "0.3.8")),
        .package(id: "p-x9.MachOKit", .upToNextMajor(from: "0.46.1")),
        .package(id: "tuist.FileSystem", .upToNextMajor(from: "0.19.5")),
        .package(id: "apple.swift-system", from: "1.5.0"),
        .package(id: "apple.swift-crypto", from: "3.0.0"),
        .package(id: "swiftlang.swift-subprocess", exact: "0.4.0"),
        .package(id: "crspybits.swift-log-file", .upToNextMajor(from: "0.1.0")),
        .package(id: "tuist.Noora", from: "0.55.0"),
        .package(
            id: "frazer-rbsn.OrderedSet", .upToNextMajor(from: "2.0.0")
        ),
        .package(id: "grpc.grpc-swift-2", from: "2.0.0"),
        .package(id: "apple.swift-protobuf", exact: "1.38.1"),
        .package(id: "grpc.grpc-swift-protobuf", from: "2.0.0"),
        .package(id: "grpc.grpc-swift-nio-transport", from: "2.9.2"),
        .package(id: "apple.swift-nio", from: "2.97.1"),
        .package(id: "apple.swift-nio-ssl", from: "2.37.4"),
        .package(id: "facebook.zstd", from: "1.5.0"),
        .package(id: "chrisaljoudi.swift-log-oslog", .upToNextMajor(from: "0.2.2")),
        .package(id: "MobileNativeFoundation.XCLogParser", .upToNextMajor(from: "0.2.50")),
        .package(id: "1024jp.gzipswift", .upToNextMajor(from: "5.2.0")),
        .package(path: "server/native/xcactivitylog_nif"),
        .package(id: "swiftyJSON.SwiftyJSON", .upToNextMajor(from: "5.0.2")),
        .package(id: "swiftGen.StencilSwiftKit", exact: "2.10.1"),
        .package(id: "swiftGen.SwiftGen", exact: "6.6.2"),
        .package(id: "sparkle-project.Sparkle", from: "2.6.4"),
        .package(id: "kean.Nuke", .upToNextMajor(from: "12.8.0")),
        .package(
            url: "https://github.com/lfroms/fluid-menu-bar-extra",
            .upToNextMajor(from: "1.1.0")
        ),
        .package(id: "tuist.sdk", .upToNextMajor(from: "0.2.0")),
        // Per-test coverage evidence for the unit and acceptance test targets (Module.swift).
        .package(id: "tuist.TestCoverageAttribution", .upToNextMinor(from: "0.6.0")),
        .package(id: "apple.swift-collections", "1.1.4"..<"1.3.0"),
        .package(id: "apple.swift-service-context", .upToNextMajor(from: "1.0.0")),
        .package(id: "pointfreeco.swift-snapshot-testing", .upToNextMajor(from: "1.18.1")),
        .package(id: "leif-ibsen.SwiftECC", exact: "5.5.0"),
        .package(id: "dduan.TOMLDecoder", from: "0.4.1"),
        .package(id: "apple.swift-algorithms", from: "1.2.1"),
        .package(id: "swiftlang.swift-docc-plugin", from: "1.4.6"),
        .package(name: "XCResultNIF", path: "server/native/xcresult_nif"),
        .package(id: "stephencelis.SQLite_swift", from: "0.16.0"),
        // Renders the app's SwiftUI previews as snapshots (app/Tests/TuistAppSnapshotTests).
        .package(url: "https://github.com/tuist/snapshots", .upToNextMinor(from: "0.1.0")),
    ],
    targets: targets,
    swiftLanguageModes: [.v5]
)
