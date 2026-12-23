import Foundation
import ProjectDescription

public enum Module: String, CaseIterable {
    case tuist
    case tuistBenchmark = "tuistbenchmark"
    case tuistFixtureGenerator = "tuistfixturegenerator"
    case xcodeGraph = "XcodeGraph"
    case xcodeMetadata = "XcodeMetadata"
    case xcodeGraphMapper = "XcodeGraphMapper"
    case projectDescription = "ProjectDescription"
    case projectAutomation = "ProjectAutomation"
    case acceptanceTesting = "TuistAcceptanceTesting"
    case testSupport = "TuistTestSupport"
    case testing = "TuistTesting"
    case constants = "TuistConstants"
    case environment = "TuistEnvironment"
    case environmentTesting = "TuistEnvironmentTesting"
    case logging = "TuistLogging"
    case support = "TuistSupport"
    case kit = "TuistKit"
    case core = "TuistCore"
    case generator = "TuistGenerator"
    case scaffold = "TuistScaffold"
    case loader = "TuistLoader"
    case plugin = "TuistPlugin"
    case migration = "TuistMigration"
    case dependencies = "TuistDependencies"
    case automation = "TuistAutomation"
    case server = "TuistServer"
    case rosalind = "Rosalind"
    case oidc = "TuistOIDC"
    case hasher = "TuistHasher"
    case cache = "TuistCache"
    case simulator = "TuistSimulator"
    case xcActivityLog = "TuistXCActivityLog"
    case git = "TuistGit"
    case rootDirectoryLocator = "TuistRootDirectoryLocator"
    case process = "TuistProcess"
    case ci = "TuistCI"
    case xcodeProjectOrWorkspacePathLocator = "TuistXcodeProjectOrWorkspacePathLocator"
    case xcodeBuildProducts = "TuistXcodeBuildProducts"
    case xcResultService = "TuistXCResultService"
    case cas = "TuistCAS"
    case reapi = "TuistREAPI"
    case casAnalytics = "TuistCASAnalytics"
    case launchctl = "TuistLaunchctl"
    case jobSummary = "TuistJobSummary"
    case http = "TuistHTTP"
    case har = "TuistHAR"
    case cacheCommand = "TuistCacheCommand"
    case bazelCommand = "TuistBazelCommand"
    case cargoCommand = "TuistCargoCommand"
    case authCommand = "TuistAuthCommand"
    case envKey = "TuistEnvKey"
    case versionCommand = "TuistVersionCommand"
    case nooraExtension = "TuistNooraExtension"
    case tuistExtension = "TuistExtension"
    case alert = "TuistAlert"
    case threadSafe = "TuistThreadSafe"
    case macOSSDK = "TuistMacOSSDK"
    case userInputReader = "TuistUserInputReader"
    case encodable = "TuistEncodable"
    case uniqueIDGenerator = "TuistUniqueIDGenerator"
    case coverageMapping = "TuistCoverageMapping"
    case opener = "TuistOpener"
    case config = "TuistConfig"
    case configLoader = "TuistConfigLoader"
    case nooraTesting = "TuistNooraTesting"
    case loggerTesting = "TuistLoggerTesting"
    case swifterPMCore = "SwifterPMCore"
    case accountCommand = "TuistAccountCommand"
    case organizationCommand = "TuistOrganizationCommand"
    case projectCommand = "TuistProjectCommand"
    case bundleCommand = "TuistBundleCommand"
    case registryCommand = "TuistRegistryCommand"
    case buildCommand = "TuistBuildCommand"
    case generateCommand = "TuistGenerateCommand"
    case testCommand = "TuistTestCommand"
    case initCommand = "TuistInitCommand"
    case runCommand = "TuistRunCommand"
    case runnerCommand = "TuistRunnerCommand"
    case sandboxCommand = "TuistSandboxCommand"
    case snapshotsCommand = "TuistSnapshotsCommand"
    case coverageCommand = "TuistCoverageCommand"
    case shareCommand = "TuistShareCommand"
    case inspectCommand = "TuistInspectCommand"
    case android = "TuistAndroid"
    case machineMetrics = "TuistMachineMetrics"
    case appleArchiver = "TuistAppleArchiver"

    func forceStaticLinking() -> Bool {
        return Environment.forceStaticLinking.getBoolean(default: false)
    }

    public static func includeEE() -> Bool {
        return Environment.ee.getBoolean(default: false)
    }

    public static func allTargets() -> [Target] {
        var targets = Module.allCases.flatMap(\.targets)
        targets.append(contentsOf: cacheEETargets())
        targets.append(contentsOf: serverAcceptanceTargets())
        targets.append(contentsOf: xcResultParserTargets())
        return targets
    }

    public static let serverAcceptanceTestsTargetName = "TuistServerAcceptanceTests"

    /// Acceptance tests that exercise a running Tuist server end to end, rather than the
    /// command-line tool on its own.
    ///
    /// They live in their own target because the deploy cascade runs them against the freshly
    /// deployed canary before promoting to production, and a promotion gate has to be a suite
    /// somebody chose, not a filter over a larger one.
    public static func serverAcceptanceTargets() -> [Target] {
        [
            .target(
                name: serverAcceptanceTestsTargetName,
                destinations: [.mac],
                product: .unitTests,
                bundleId: "dev.tuist.TuistServerAcceptanceTests",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: ["cli/Tests/TuistServerAcceptanceTests"],
                dependencies: Module.kit.acceptanceTestDependencies,
                metadata: .metadata(tags: ["domain:server", "layer:testing"])
            ),
        ]
    }

    public static func xcResultParserTargets() -> [Target] {
        [
            .target(
                name: "XCResultParser",
                destinations: [.mac],
                product: .staticFramework,
                bundleId: "dev.tuist.XCResultParser",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: ["server/native/xcresult_nif/Sources/XCResultParser/"],
                dependencies: [
                    .external(name: "Path"),
                    .external(name: "FileSystem"),
                    .external(name: "Subprocess"),
                    .external(name: "SystemPackage"),
                    .external(name: "Mockable"),
                ],
                settings: .settings(
                    base: ["MACOSX_DEPLOYMENT_TARGET": "15.0"],
                    configurations: [
                        .debug(
                            name: "Debug",
                            settings: [
                                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) MOCKING",
                            ],
                            xcconfig: nil
                        ),
                        .release(
                            name: "Release",
                            settings: [:],
                            xcconfig: nil
                        ),
                    ]
                ),
                metadata: .metadata(tags: ["domain:testing", "layer:support"])
            ),
        ]
    }

    public static func cacheEETargets() -> [Target] {
        guard includeEE() else { return [] }

        return [
            .target(
                name: "TuistCacheEE",
                destinations: [.mac],
                product: .staticFramework,
                bundleId: "dev.tuist.TuistCacheEE",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: ["cli/TuistCacheEE/Sources/"],
                dependencies: [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.cache.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.reapi.targetName),
                    .external(name: "SwiftProtobuf"),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.appleArchiver.targetName),
                    .external(name: "Path"),
                    .external(name: "FileSystem"),
                    .external(name: "SwiftECC"),
                    .external(name: "CryptoSwift"),
                    .external(name: "Noora"),
                    .external(name: "HTTPTypes"),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "OpenAPIURLSession"),
                    .external(name: "Mockable"),
                ],
                settings: .settings(
                    configurations: [
                        .debug(
                            name: "Debug",
                            settings: [
                                "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) MOCKING",
                            ],
                            xcconfig: nil
                        ),
                        .release(
                            name: "Release",
                            settings: [:],
                            xcconfig: nil
                        ),
                    ]
                ),
                metadata: .metadata(tags: ["domain:generation", "layer:feature", "ee:true"])
            ),
            .target(
                name: "TuistCacheEETests",
                destinations: [.mac],
                product: .unitTests,
                bundleId: "dev.tuist.TuistCacheEETests",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: [.folder("cli/Tests/TuistCacheEETests")],
                dependencies: [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.cache.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.reapi.targetName),
                    .external(name: "SwiftProtobuf"),
                    .external(name: "GRPCCore"),
                    .external(name: "GRPCNIOTransportHTTP2"),
                    .external(name: "GRPCProtobuf"),
                    .target(name: Module.config.targetName),
                    .target(name: "TuistCacheEE"),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.appleArchiver.targetName),
                    .external(name: "Path"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "Mockable"),
                    .external(name: "HTTPTypes"),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "OpenAPIURLSession"),
                    .external(name: "TestCoverageAttribution"),
                ],
                metadata: .metadata(tags: ["domain:generation", "layer:testing", "ee:true"])
            ),
            .target(
                name: "TuistCacheEEAcceptanceTests",
                destinations: [.mac],
                product: .unitTests,
                bundleId: "dev.tuist.TuistCacheEEAcceptanceTests",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: ["cli/Tests/TuistCacheEEAcceptanceTests"],
                dependencies: [
                    .target(name: Module.testSupport.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.cache.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.reapi.targetName),
                    .external(name: "SwiftProtobuf"),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: "TuistCacheEE"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "XcodeProj"),
                    .external(name: "Path"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "Mockable"),
                    .external(name: "TSCTestSupport"),
                    .external(name: "TestCoverageAttribution"),
                ],
                metadata: .metadata(tags: ["domain:generation", "layer:testing", "ee:true"])
            ),
            .target(
                name: "TuistCoverageSelectionAcceptanceTests",
                destinations: [.mac],
                product: .unitTests,
                bundleId: "dev.tuist.TuistCoverageSelectionAcceptanceTests",
                deploymentTargets: .macOS("15.0"),
                infoPlist: .default,
                buildableFolders: ["cli/Tests/TuistCoverageSelectionAcceptanceTests"],
                dependencies: [
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.testSupport.targetName),
                    .target(name: "TuistCacheEE"),
                    .external(name: "FileSystem"),
                    .external(name: "Path"),
                ],
                metadata: .metadata(tags: ["domain:testing", "layer:testing", "ee:true"])
            ),
        ]
    }

    public var isRunnable: Bool {
        switch self {
        case .tuistFixtureGenerator, .tuist, .tuistBenchmark:
            return true
        default:
            return false
        }
    }

    public var acceptanceTestTargets: [Target] {
        var targets: [Target] = []

        if let acceptanceTestsTargetName {
            targets.append(
                target(
                    name: acceptanceTestsTargetName,
                    product: .unitTests,
                    dependencies: acceptanceTestDependencies,
                    isTestingTarget: false
                )
            )
        }

        return targets
    }

    public var unitTestTargets: [Target] {
        var targets: [Target] = []

        if let unitTestsTargetName {
            targets.append(
                target(
                    name: unitTestsTargetName,
                    product: .unitTests,
                    dependencies: unitTestDependencies + [.external(name: "TestCoverageAttribution")],
                    isTestingTarget: false
                )
            )
        }

        return targets
    }

    public var testTargets: [Target] {
        return unitTestTargets + acceptanceTestTargets
    }

    public var targets: [Target] {
        let targets: [Target] = sourceTargets
        return targets + testTargets
    }

    public var sourceTargets: [Target] {
        let isStaticProduct = product == .staticLibrary || product == .staticFramework
        let isTestingTarget = targetName == Module.acceptanceTesting.targetName || targetName == Module.environmentTesting
            .targetName
        return [
            target(
                name: targetName,
                product: product,
                dependencies: dependencies + (isStaticProduct ? [.external(name: "Mockable")] : []),
                isTestingTarget: isTestingTarget
            ),
        ]
    }

    fileprivate var sharedDependencies: [TargetDependency] {
        return [
            .external(name: "Path"),
            .external(name: "SystemPackage"),
        ]
    }

    public var acceptanceTestsTargetName: String? {
        switch self {
        case .kit, .automation, .dependencies, .generator:
            return "\(rawValue)AcceptanceTests"
        default:
            return nil
        }
    }

    public var unitTestsTargetName: String? {
        switch self {
        case .tuist, .tuistBenchmark, .tuistFixtureGenerator, .projectAutomation,
             .projectDescription,
             .acceptanceTesting, .simulator, .testing, .environmentTesting,
             .constants, .environment,
             .envKey, .versionCommand, .encodable,
             .uniqueIDGenerator, .coverageMapping, .opener, .nooraExtension, .alert, .threadSafe, .macOSSDK,
             .tuistExtension, .config, .nooraTesting, .loggerTesting,
             .accountCommand, .organizationCommand, .projectCommand, .bundleCommand,
             .registryCommand, .generateCommand,
             .runCommand, .shareCommand, .inspectCommand:
            return nil
        default:
            return "\(rawValue)Tests"
        }
    }

    public var targetName: String {
        rawValue
    }

    public var product: Product {
        switch self {
        case .tuist, .tuistBenchmark, .tuistFixtureGenerator:
            return .commandLineTool
        case .projectAutomation, .projectDescription:
            return forceStaticLinking() ? .staticFramework : .framework
        default:
            return .staticFramework
        }
    }

    public var acceptanceTestDependencies: [TargetDependency] {
        let dependencies: [TargetDependency] =
            switch self {
            case .generator:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .external(name: "XcodeProj"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: "TuistProcess"),
                ]
            case .automation:
                [
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.initCommand.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.xcResultService.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: "XCResultParser"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "XcodeProj"),
                    .target(name: "TuistProcess"),
                ]
            case .dependencies:
                [
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.registryCommand.targetName),
                    .external(name: "XcodeProj"),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .kit:
                [
                    .target(name: Module.acceptanceTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.initCommand.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.accountCommand.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.projectCommand.targetName),
                    .target(name: Module.runCommand.targetName),
                    .target(name: Module.shareCommand.targetName),
                    .target(name: Module.inspectCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.alert.targetName),
                    .external(name: "XcodeProj"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: "TuistProcess"),
                ]
            default:
                []
            }
        return dependencies + [.target(name: Module.projectDescription.targetName)] + sharedDependencies + [
            .external(name: "TestCoverageAttribution"),
        ]
    }

    public var strictConcurrencySetting: String? {
        switch self {
        case .projectAutomation, .projectDescription:
            return "complete"
        case .support:
            return "targeted"
        default:
            return nil
        }
    }

    public var tags: [String] {
        var moduleTags: [String] = []

        // Domain tags
        switch self {
        case .projectDescription, .projectAutomation, .xcodeGraph, .xcodeMetadata, .xcodeGraphMapper, .support, .core,
             .swifterPMCore,
             .constants, .environment, .logging, .userInputReader, .config:
            moduleTags.append("domain:foundation")
        case .generator, .hasher, .cache:
            moduleTags.append("domain:generation")
        case .loader, .scaffold:
            moduleTags.append("domain:project-loading")
        case .dependencies:
            moduleTags.append("domain:dependencies")
        case .server, .rosalind, .oidc:
            moduleTags.append("domain:server")
        case .kit:
            moduleTags.append("domain:cli")
        case .tuist, .tuistBenchmark, .tuistFixtureGenerator:
            moduleTags.append("domain:cli-tools")
        case .testSupport, .testing, .acceptanceTesting, .environmentTesting, .nooraTesting, .loggerTesting:
            moduleTags.append("domain:testing")
        case .automation:
            moduleTags.append("domain:automation")
        case .migration:
            moduleTags.append("domain:migration")
        case .plugin:
            moduleTags.append("domain:plugins")
        case .simulator, .xcActivityLog, .git, .rootDirectoryLocator,
             .process, .ci, .cas, .reapi, .casAnalytics, .launchctl, .xcResultService, .xcodeProjectOrWorkspacePathLocator,
             .xcodeBuildProducts,
             .http, .har, .configLoader, .machineMetrics, .appleArchiver, .jobSummary:
            moduleTags.append("domain:infrastructure")
        case .cacheCommand, .bazelCommand, .cargoCommand, .authCommand, .envKey, .versionCommand,
             .accountCommand, .organizationCommand, .projectCommand, .bundleCommand,
             .registryCommand, .buildCommand, .generateCommand, .testCommand,
             .initCommand, .runCommand, .runnerCommand, .sandboxCommand, .snapshotsCommand, .coverageCommand, .shareCommand,
             .inspectCommand, .android:
            moduleTags.append("domain:cli")
        case .nooraExtension, .alert, .threadSafe, .macOSSDK, .encodable, .uniqueIDGenerator, .coverageMapping, .opener:
            moduleTags.append("domain:foundation")
        case .tuistExtension:
            moduleTags.append("domain:generation")
        }

        // Layer tags
        switch self {
        case .projectDescription, .projectAutomation, .xcodeGraph, .xcodeMetadata, .xcodeGraphMapper, .support, .core,
             .swifterPMCore,
             .constants, .environment, .logging, .nooraExtension, .alert, .threadSafe, .macOSSDK, .encodable,
             .uniqueIDGenerator, .coverageMapping, .opener, .config:
            moduleTags.append("layer:foundation")
        case .tuist, .tuistBenchmark, .tuistFixtureGenerator:
            moduleTags.append("layer:tool")
        case .testSupport, .testing, .acceptanceTesting, .environmentTesting, .nooraTesting, .loggerTesting:
            moduleTags.append("layer:testing")
        default:
            moduleTags.append("layer:feature")
        }

        return moduleTags
    }

    public var dependencies: [TargetDependency] {
        var dependencies: [TargetDependency] =
            switch self {
            case .process:
                [
                    .external(name: "Mockable"),
                    .external(name: "Path"),
                    .external(name: "Subprocess"),
                    .external(name: "SystemPackage"),
                ]
            case .xcodeGraph:
                [
                    .external(name: "AnyCodable"),
                ]
            case .xcodeMetadata:
                [
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "MachOKitC"),
                ]
            case .xcodeGraphMapper:
                [
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcodeMetadata.targetName),
                    .external(name: "Subprocess"),
                    .external(name: "FileSystem"),
                    .external(name: "XcodeProj"),
                ]
            case .constants:
                []
            case .environment:
                [
                    .external(name: "FileSystem"),
                ]
            case .environmentTesting:
                [
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "Path"),
                ]
            case .nooraTesting:
                [
                    .external(name: "Noora"),
                    .external(name: "Logging"),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .xctest,
                ]
            case .loggerTesting:
                [
                    .target(name: Module.logging.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "Logging"),
                    .xctest,
                ]
            case .logging:
                [
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.alert.targetName, condition: .when([.macos])),
                    .external(name: "Logging"),
                    .external(name: "FileSystem"),
                    .external(name: "LoggingOSLog", condition: .when([.macos])),
                ]
            case .testSupport:
                [.external(name: "SnapshotTesting"), .xctest]
            case .testing:
                [
                    .target(name: Module.testSupport.targetName),
                    .target(name: Module.process.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.macOSSDK.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "XcodeProj"),
                    .external(name: "Difference"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "Subprocess"),
                    .external(name: "Logging"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Noora"),
                    .xctest,
                ]
            case .acceptanceTesting:
                [
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.accountCommand.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.initCommand.targetName),
                    .target(name: Module.organizationCommand.targetName),
                    .target(name: Module.projectCommand.targetName),
                    .target(name: Module.registryCommand.targetName),
                    .target(name: Module.runCommand.targetName),
                    .target(name: Module.runnerCommand.targetName),
                    .target(name: Module.shareCommand.targetName),
                    .target(name: Module.inspectCommand.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "XcodeProj"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "ArgumentParser"),
                    .target(name: "TuistProcess"),
                ]
            case .tuist:
                [
                    .target(name: Module.swifterPMCore.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.cargoCommand.targetName),
                    .target(name: Module.bazelCommand.targetName),
                    .target(name: Module.accountCommand.targetName),
                    .target(name: Module.organizationCommand.targetName),
                    .target(name: Module.projectCommand.targetName),
                    .target(name: Module.bundleCommand.targetName),
                    .target(name: Module.registryCommand.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.initCommand.targetName),
                    .target(name: Module.runCommand.targetName),
                    .target(name: Module.runnerCommand.targetName),
                    .target(name: Module.sandboxCommand.targetName),
                    .target(name: Module.snapshotsCommand.targetName),
                    .target(name: Module.coverageCommand.targetName),
                    .target(name: Module.shareCommand.targetName),
                    .target(name: Module.inspectCommand.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.har.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.versionCommand.targetName),
                    .target(name: Module.snapshotsCommand.targetName),
                    .external(name: "GraphViz"),
                    .external(name: "ArgumentParser"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "Noora"),
                    .external(name: "OpenAPIRuntime"),
                ] + (Self.includeEE() ? [.target(name: "TuistCacheEE")] : [])
            case .tuistBenchmark:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                ]
            case .tuistFixtureGenerator:
                [
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "ArgumentParser"),
                ]
            case .projectAutomation, .projectDescription:
                []
            case .swifterPMCore:
                [
                    .external(name: "ArgumentParser"),
                    .external(name: "Crypto"),
                    .external(name: "FileSystem"),
                    .external(name: "Subprocess"),
                ]
            case .support:
                [
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "AnyCodable"),
                    .external(name: "XcodeProj"),
                    .external(name: "Logging"),
                    .external(name: "ZIPFoundation"),
                    .external(name: "Difference"),
                    .target(name: "TuistProcess"),
                    .external(name: "LoggingOSLog"),
                    .external(name: "Noora"),
                    .external(name: "XCLogParser"),
                    .external(name: "OrderedSet"),
                    .external(name: "Crypto"),
                    .target(name: Module.swifterPMCore.targetName),
                ]
            case .kit:
                [
                    .target(name: Module.coverageMapping.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.jobSummary.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.generator.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.projectAutomation.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.dependencies.targetName),
                    .target(name: Module.migration.targetName),
                    .target(name: Module.plugin.targetName),
                    .target(name: Module.cache.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.xcActivityLog.targetName),
                    .target(name: Module.ci.targetName, condition: .when([.macos])),
                    .target(name: Module.process.targetName, condition: .when([.macos])),
                    .target(name: Module.xcodeProjectOrWorkspacePathLocator.targetName),
                    .target(name: Module.xcResultService.targetName),
                    .target(name: "XCResultParser"),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.appleArchiver.targetName, condition: .when([.macos])),
                    .target(name: Module.casAnalytics.targetName),
                    .target(name: Module.launchctl.targetName),
                    .target(name: Module.machineMetrics.targetName),
                    .target(name: Module.oidc.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.har.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.versionCommand.targetName),
                    .target(name: Module.snapshotsCommand.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.encodable.targetName),
                    .target(name: Module.uniqueIDGenerator.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcodeGraphMapper.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "GraphViz"),
                    .external(name: "AnyCodable"),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "OpenAPIURLSession"),
                    .external(name: "Noora"),
                    .external(name: "SwiftyJSON"),
                    .target(name: Module.rosalind.targetName),
                ] + (Self.includeEE() ? [.target(name: "TuistCacheEE")] : [])
            case .core:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "XcodeProj"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "AnyCodable"),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .target(name: Module.xcodeMetadata.targetName),
                ]
            case .generator:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftGenKit"),
                    .external(name: "PathKit"),
                    .external(name: "StencilSwiftKit"),
                    .external(name: "XcodeProj"),
                    .external(name: "GraphViz"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "Stencil"),
                ]
            case .scaffold:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "PathKit"),
                    .external(name: "StencilSwiftKit"),
                ]
            case .loader:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.macOSSDK.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .external(name: "XcodeProj"),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .plugin:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .migration:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "PathKit"),
                    .external(name: "XcodeProj"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                ]
            case .dependencies:
                [
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "Logging"),
                ]
            case .automation:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .external(name: "XcodeProj"),
                    .external(name: "XcbeautifyLib"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .rosalind:
                [
                    .external(name: "Crypto"),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .external(name: "MachOKit", condition: .when([.macos])),
                    .external(name: "SwiftProtobuf"),
                    .external(name: "Logging"),
                    .external(name: "ZIPFoundation"),
                ]
            case .server:
                [
                    .target(name: Module.android.targetName),
                    .target(name: Module.alert.targetName, condition: .when([.macos])),
                    .target(name: Module.config.targetName, condition: .when([.macos])),
                    .target(name: Module.support.targetName, condition: .when([.macos])),
                    .target(name: Module.core.targetName, condition: .when([.macos])),
                    .target(name: Module.http.targetName),
                    .target(name: Module.constants.targetName, condition: .when([.macos])),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.uniqueIDGenerator.targetName),
                    .target(name: Module.xcActivityLog.targetName, condition: .when([.macos])),
                    .target(name: Module.xcResultService.targetName, condition: .when([.macos])),
                    .target(name: "XCResultParser", condition: .when([.macos])),
                    .target(name: Module.machineMetrics.targetName, condition: .when([.macos])),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.appleArchiver.targetName, condition: .when([.macos])),
                    .target(name: Module.automation.targetName, condition: .when([.macos])),
                    .target(name: Module.ci.targetName, condition: .when([.macos])),
                    .target(name: Module.process.targetName, condition: .when([.macos])),
                    .target(name: Module.oidc.targetName, condition: .when([.macos])),
                    .target(name: Module.git.targetName, condition: .when([.macos])),
                    .target(name: Module.xcodeBuildProducts.targetName, condition: .when([.macos])),
                    .external(name: "FileSystem"),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "OpenAPIURLSession"),
                    .external(name: "HTTPTypes"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: "TuistProcess", condition: .when([.macos])),
                    .target(name: Module.rosalind.targetName, condition: .when([.macos])),
                    .external(name: "KeychainAccess"),
                    .external(name: "Crypto"),
                ]
            case .hasher:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .external(name: "OrderedSet"),
                    .external(name: "Logging"),
                    .external(name: "TSCBasic"),
                ]
            case .cache:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "Crypto"),
                    .external(name: "FileSystem"),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "OpenAPIURLSession"),
                    .external(name: "HTTPTypes"),
                ]
            case .simulator:
                [
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .xcActivityLog:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.casAnalytics.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "Algorithms"),
                    .external(name: "FileSystem"),
                    .external(name: "Logging"),
                    .external(name: "XCLogParser"),
                    .external(name: "XCActivityLogParser"),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .rootDirectoryLocator:
                [
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                ]
            case .config:
                [
                    .target(name: Module.constants.targetName),
                    .external(name: "SwiftToolsSupport-auto"),
                ]
            case .configLoader:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "TOMLDecoder"),
                ]
            case .git:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .ci:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                ]
            case .xcodeProjectOrWorkspacePathLocator:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                ]
            case .xcodeBuildProducts:
                [
                    .target(name: Module.environment.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "Crypto"),
                ]
            case .xcResultService:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: "XCResultParser"),
                    .external(name: "FileSystem"),
                    .external(name: "Logging"),
                ]
            case .cas:
                [
                    .external(name: "FileSystem"),
                    .external(name: "Path"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: Module.server.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                ]
            case .reapi:
                [
                    .external(name: "Crypto"),
                    .external(name: "FileSystem"),
                    .external(name: "libzstd"),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.http.targetName),
                    .external(name: "NIOCore"),
                    .external(name: "NIOSSL"),
                    .target(name: Module.logging.targetName),
                    .external(name: "GRPCCore"),
                    .external(name: "GRPCNIOTransportHTTP2"),
                    .external(name: "GRPCProtobuf"),
                    .external(name: "SwiftProtobuf"),
                    .external(name: "Mockable"),
                ]
            case .casAnalytics:
                [
                    .target(name: Module.environment.targetName),
                    .external(name: "CASAnalyticsDatabase"),
                ]
            case .launchctl:
                [
                    .target(name: "TuistProcess"),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                ]
            case .jobSummary:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.ci.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                ]
            case .oidc:
                [
                    .target(name: Module.http.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                ]
            case .http:
                [
                    .external(name: "Crypto"),
                    .target(name: Module.alert.targetName, condition: .when([.macos])),
                    .target(name: Module.support.targetName, condition: .when([.macos])),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.har.targetName, condition: .when([.macos])),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "HTTPTypes"),
                    .external(name: "FileSystem"),
                ]
            case .har:
                [
                    .target(name: Module.support.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.logging.targetName),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "HTTPTypes"),
                ]
            case .cacheCommand:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.loader.targetName, condition: .when([.macos])),
                    .target(name: Module.support.targetName, condition: .when([.macos])),
                    .target(name: Module.tuistExtension.targetName, condition: .when([.macos])),
                    .target(name: Module.alert.targetName, condition: .when([.macos])),
                    .target(name: Module.encodable.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "Logging"),
                    .external(name: "Noora"),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .cargoCommand:
                [
                    .target(name: Module.coverageMapping.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.reapi.targetName),
                    .external(name: "Crypto"),
                    .target(name: Module.process.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.ci.targetName),
                    .target(name: Module.git.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "TOMLDecoder"),
                ]
            case .bazelCommand:
                [
                    .target(name: "TuistProcess"),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.reapi.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.support.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "Noora"),
                ]
            case .authCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.oidc.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .target(name: Module.loader.targetName, condition: .when([.macos])),
                    .target(name: Module.support.targetName, condition: .when([.macos])),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "FileSystem"),
                ]
            case .envKey:
                [
                    .target(name: Module.environment.targetName),
                    .external(name: "ArgumentParser"),
                ]
            case .versionCommand:
                [
                    .target(name: Module.constants.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                ]
            case .nooraExtension:
                [
                    .external(name: "Noora"),
                ]
            case .alert:
                [
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .external(name: "Noora"),
                    .external(name: "OrderedSet"),
                ]
            case .threadSafe:
                []
            case .macOSSDK:
                [
                    .target(name: Module.threadSafe.targetName),
                    .target(name: "TuistProcess"),
                ]
            case .encodable:
                [
                    .external(name: "SwiftToolsSupport"),
                ]
            case .uniqueIDGenerator:
                [
                    .external(name: "Mockable"),
                ]
            case .coverageMapping:
                [
                    .external(name: "Crypto"),
                    .external(name: "ZIPFoundation"),
                ]
            case .opener:
                [
                    .target(name: Module.logging.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "Mockable"),
                ]
            case .userInputReader:
                [
                    .target(name: Module.logging.targetName),
                    .external(name: "Logging"),
                    .external(name: "Mockable"),
                ]
            case .tuistExtension:
                [
                    .target(name: Module.cache.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.generator.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "ArgumentParser"),
                ]
            case .accountCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .organizationCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.encodable.targetName),
                    .target(name: Module.opener.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .projectCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.encodable.targetName),
                    .target(name: Module.opener.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .bundleCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "OpenAPIURLSession"),
                ]
            case .registryCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.support.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .buildCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .generateCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.support.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .testCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.snapshotsCommand.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Logging"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                ]
            case .initCommand:
                [
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.bazelCommand.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .android:
                [
                    .target(name: Module.logging.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess", condition: .when([.macos])),
                    .external(name: "Mockable"),
                ]
            case .machineMetrics:
                [
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "TSCBasic"),
                ]
            case .appleArchiver:
                [
                    .external(name: "Path"),
                    .external(name: "Mockable"),
                ]
            case .shareCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.encodable.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.android.targetName),
                    .target(name: Module.git.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "Mockable"),
                ]
            case .runCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.android.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.process.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "Mockable"),
                ]
            case .snapshotsCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.alert.targetName),
                    .external(name: "Crypto"),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                ]
            case .coverageCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.alert.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "Mockable"),
                ]
            case .sandboxCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.process.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.http.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    // SandboxWebSocket's Linux client: `tuist inspect dependencies` reads its imports on macOS too.
                    .external(name: "Crypto"),
                    .external(name: "NIOCore"),
                    .external(name: "NIOPosix"),
                    .external(name: "NIOSSL"),
                ]
            case .runnerCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.http.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "Path"),
                ]
            case .inspectCommand:
                [
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.encodable.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.kit.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.xcActivityLog.targetName),
                    .target(name: Module.xcodeProjectOrWorkspacePathLocator.targetName),
                    .target(name: Module.xcResultService.targetName),
                    .target(name: "XCResultParser"),
                    .target(name: Module.machineMetrics.targetName),
                    .target(name: Module.casAnalytics.targetName),
                    .target(name: Module.ci.targetName, condition: .when([.macos])),
                    .target(name: Module.process.targetName, condition: .when([.macos])),
                    .target(name: Module.config.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .external(name: "Noora"),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .target(name: Module.rosalind.targetName),
                    .external(name: "Mockable"),
                    .target(name: "TuistProcess"),
                    .target(name: Module.xcodeGraph.targetName),
                ]
            }
        if self != .projectDescription, self != .projectAutomation {
            dependencies.append(contentsOf: sharedDependencies)
        }
        return dependencies
    }

    public var unitTestDependencies: [TargetDependency] {
        if self == .swifterPMCore {
            return sharedDependencies + [
                .target(name: targetName), .external(name: "FileSystem"), .external(name: "FileSystemTesting"),
            ]
        }
        var dependencies: [TargetDependency] =
            switch self {
            case .tuist, .tuistBenchmark, .acceptanceTesting, .simulator, .testing, .environmentTesting,
                 .constants, .environment, .nooraTesting, .loggerTesting, .swifterPMCore,
                 .envKey, .versionCommand, .nooraExtension, .tuistExtension, .alert, .threadSafe, .macOSSDK, .encodable,
                 .uniqueIDGenerator, .coverageMapping, .opener, .config,
                 .accountCommand, .organizationCommand, .projectCommand, .bundleCommand,
                 .registryCommand, .generateCommand,
                 .runCommand, .shareCommand, .inspectCommand:
                []
            case .android:
                [
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.process.targetName),
                ]
            case .reapi:
                [
                    .target(name: Module.testSupport.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.http.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "NIOSSL"),
                    .external(name: "NIOCore"),
                    .external(name: "NIOPosix"),
                    .external(name: "NIOTLS"),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "GRPCCore"),
                    .external(name: "GRPCNIOTransportHTTP2"),
                ]
            case .snapshotsCommand:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraTesting.targetName),
                ]
            case .coverageCommand:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .external(name: "ArgumentParser"),
                ]
            case .runnerCommand, .sandboxCommand:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ] + (self == .sandboxCommand ? [.external(name: "Crypto")] : [])
            case .xcodeGraph:
                []
            case .testSupport, .logging, .process:
                [
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .xcodeMetadata:
                [
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .xcodeGraphMapper:
                [
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcodeMetadata.targetName),
                    .external(name: "AEXML"),
                    .external(name: "FileSystem"),
                    .external(name: "PathKit"),
                    .external(name: "XcodeProj"),
                ]
            case .machineMetrics:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .appleArchiver:
                [
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .buildCommand:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.server.targetName),
                    .external(name: "ArgumentParser"),
                ]
            case .testCommand:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.server.targetName),
                    .external(name: "Noora"),
                ]
            case .configLoader:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .cacheCommand:
                [
                    .target(name: Module.cas.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .cargoCommand:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.process.targetName),
                    .target(name: Module.reapi.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.testSupport.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "ArgumentParser"),
                    .external(name: "GRPCCore"),
                    .external(name: "GRPCNIOTransportHTTP2"),
                ]
            case .bazelCommand:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.reapi.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "Noora"),
                ]
            case .userInputReader:
                [
                    .target(name: Module.testing.targetName),
                ]
            case .authCommand:
                [
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.oidc.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .initCommand:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .external(name: "Noora"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: "TuistProcess"),
                ]
            case .har:
                [
                    .target(name: Module.testing.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "HTTPTypes"),
                    .external(name: "OpenAPIRuntime"),
                ]
            case .tuistFixtureGenerator:
                [
                    .target(name: Module.projectDescription.targetName),
                ]
            case .support:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: "TuistProcess"),
                    .target(name: Module.swifterPMCore.targetName),
                ]
            case .projectDescription:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                ]
            case .projectAutomation:
                []
            case .kit:
                [
                    .target(name: Module.appleArchiver.targetName, condition: .when([.macos])),
                    .target(name: Module.coverageMapping.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.tuistExtension.targetName),
                    .target(name: Module.jobSummary.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.automation.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.cache.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.configLoader.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.dependencies.targetName),
                    .target(name: Module.generator.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.projectAutomation.targetName),
                    .target(name: Module.migration.targetName),
                    .target(name: Module.plugin.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.xcActivityLog.targetName),
                    .target(name: Module.ci.targetName, condition: .when([.macos])),
                    .target(name: Module.process.targetName, condition: .when([.macos])),
                    .target(name: Module.xcResultService.targetName),
                    .target(name: "XCResultParser"),
                    .target(name: Module.xcodeProjectOrWorkspacePathLocator.targetName),
                    .target(name: Module.launchctl.targetName),
                    .target(name: Module.machineMetrics.targetName),
                    .target(name: Module.casAnalytics.targetName),
                    .target(name: Module.oidc.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.cas.targetName),
                    .target(name: Module.authCommand.targetName),
                    .target(name: Module.cacheCommand.targetName),
                    .target(name: Module.buildCommand.targetName),
                    .target(name: Module.generateCommand.targetName),
                    .target(name: Module.testCommand.targetName),
                    .target(name: Module.organizationCommand.targetName),
                    .target(name: Module.projectCommand.targetName),
                    .target(name: Module.runCommand.targetName),
                    .target(name: Module.runnerCommand.targetName),
                    .target(name: Module.shareCommand.targetName),
                    .target(name: Module.inspectCommand.targetName),
                    .target(name: Module.android.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.envKey.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.versionCommand.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.userInputReader.targetName),
                    .target(name: Module.uniqueIDGenerator.targetName),
                    .target(name: Module.alert.targetName),
                    .target(name: Module.nooraExtension.targetName),
                    .external(name: "ArgumentParser"),
                    .external(name: "GraphViz"),
                    .external(name: "AnyCodable"),
                    .external(name: "Difference"),
                    .external(name: "XcodeProj"),
                    .external(name: "FileSystem"),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcodeGraphMapper.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "GRPCCore"),
                    .external(name: "GRPCNIOTransportHTTP2"),
                    .external(name: "SwiftyJSON"),
                    .target(name: Module.rosalind.targetName),
                    .external(name: "Noora"),
                    .target(name: "TuistProcess"),
                    .external(name: "OpenAPIRuntime"),
                ] + (Self.includeEE() ? [.target(name: "TuistCacheEE")] : [])
            case .core:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcodeGraphMapper.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.xcodeMetadata.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: "TuistProcess"),
                    .external(name: "XcodeProj"),
                ]
            case .generator:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .external(name: "PathKit"),
                    .external(name: "XcodeProj"),
                    .external(name: "GraphViz"),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.xcodeMetadata.targetName),
                    .external(name: "SwiftyJSON"),
                ]
            case .scaffold:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .external(name: "FileSystem"),
                ]
            case .loader:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.macOSSDK.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .plugin:
                [
                    .target(name: Module.config.targetName),
                    .target(name: Module.projectDescription.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.scaffold.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftToolsSupport"),
                ]
            case .migration:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.nooraTesting.targetName),
                    .target(name: Module.support.targetName),
                ]
            case .dependencies:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.loader.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                ]
            case .automation:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.xcodeBuildProducts.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystemTesting"),
                ]
            case .server:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.android.targetName),
                    .target(name: Module.appleArchiver.targetName, condition: .when([.macos])),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.git.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.logging.targetName),
                    .target(name: Module.constants.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.opener.targetName),
                    .target(name: Module.process.targetName, condition: .when([.macos])),
                    .target(name: Module.uniqueIDGenerator.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .target(name: Module.xcResultService.targetName, condition: .when([.macos])),
                    .target(name: "XCResultParser", condition: .when([.macos])),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "HTTPTypes"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "SwiftToolsSupport"),
                    .target(name: "TuistProcess"),
                ]
            case .hasher:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.threadSafe.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .cache:
                [
                    .target(name: Module.alert.targetName),
                    .target(name: Module.config.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.hasher.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.http.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .external(name: "HTTPTypes"),
                    .external(name: "OpenAPIRuntime"),
                ]
            case .xcActivityLog:
                [
                    .target(name: Module.rootDirectoryLocator.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .rootDirectoryLocator:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.core.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.constants.targetName),
                ]
            case .git:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "SwiftToolsSupport"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .ci:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                ]
            case .rosalind:
                [
                    .external(name: "FileSystem"),
                    .target(name: "TuistProcess"),
                ]
            case .xcodeProjectOrWorkspacePathLocator:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .xcodeBuildProducts:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.simulator.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.xcodeGraph.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .xcResultService:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: "XCResultParser"),
                    .external(name: "FileSystemTesting"),
                ]
            case .cas:
                [
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                    .target(name: Module.process.targetName),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.server.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                ]
            case .casAnalytics:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .launchctl:
                [
                    .target(name: Module.testing.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.loggerTesting.targetName),
                    .target(name: "TuistProcess"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            case .jobSummary:
                [
                    .target(name: Module.core.targetName),
                    .target(name: Module.ci.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "FileSystem"),
                ]
            case .oidc:
                [
                    .target(name: Module.environmentTesting.targetName),
                    .target(name: Module.environment.targetName),
                ]
            case .http:
                [
                    .target(name: Module.testSupport.targetName),
                    .external(name: "NIOCore"),
                    .external(name: "NIOPosix"),
                    .external(name: "NIOSSL"),
                    .target(name: Module.testing.targetName),
                    .target(name: Module.support.targetName),
                    .target(name: Module.environment.targetName),
                    .target(name: Module.environmentTesting.targetName),
                    .external(name: "OpenAPIRuntime"),
                    .external(name: "HTTPTypes"),
                    .external(name: "FileSystem"),
                    .external(name: "FileSystemTesting"),
                ]
            }
        dependencies =
            dependencies + sharedDependencies + [
                .target(name: targetName), .external(name: "Mockable"),
                .external(name: "SnapshotTesting"),
            ]

        if [.xcodeMetadata, .xcodeGraphMapper, .rosalind, .kit, .xcActivityLog, .xcResultService].contains(self) {
            dependencies.append(.target(name: Module.testSupport.targetName))
        }
        return dependencies
    }

    private var destinations: Destinations {
        switch self {
        case .simulator, .server, .http, .threadSafe, .uniqueIDGenerator, .opener, .logging, .environment, .cas, .constants,
             .xcodeGraph, .android:
            [.mac, .iPhone, .iPad]
        default:
            [.mac]
        }
    }

    private var deploymentTargets: DeploymentTargets {
        switch self {
        case .simulator, .server, .http, .threadSafe, .uniqueIDGenerator, .opener, .logging, .environment, .cas, .constants,
             .xcodeGraph, .android: .multiplatform(iOS: "18.0", macOS: "15.0")
        default: .macOS("15.0")
        }
    }

    fileprivate func target(
        name: String,
        product: Product,
        dependencies: [TargetDependency],
        isTestingTarget: Bool
    ) -> Target {
        var debugSettings: ProjectDescription.SettingsDictionary = [
            "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) MOCKING",
        ]
        var releaseSettings: ProjectDescription.SettingsDictionary = [:]
        if isTestingTarget {
            debugSettings["ENABLE_TESTING_SEARCH_PATHS"] = "YES"
            releaseSettings["ENABLE_TESTING_SEARCH_PATHS"] = "YES"
        }

        if let strictConcurrencySetting, product == .framework {
            debugSettings["SWIFT_STRICT_CONCURRENCY"] = .string(strictConcurrencySetting)
            releaseSettings["SWIFT_STRICT_CONCURRENCY"] = .string(strictConcurrencySetting)
        }

        let buildableFolderPath: Path
        switch product {
        case .unitTests:
            buildableFolderPath = "cli/Tests/\(name)/"
            debugSettings["CODE_SIGN_IDENTITY"] = ""
        default:
            switch self {
            case .xcodeGraph:
                buildableFolderPath = "cli/Sources/XcodeGraph/Sources/XcodeGraph/"
            case .xcodeMetadata:
                buildableFolderPath = "cli/Sources/XcodeGraph/Sources/XcodeMetadata/"
            case .xcodeGraphMapper:
                buildableFolderPath = "cli/Sources/XcodeGraph/Sources/XcodeGraphMapper/"
            case .swifterPMCore:
                buildableFolderPath = "swifterpm/Sources/swifterpm/"
            default:
                buildableFolderPath = "cli/Sources/\(name)/"
            }
        }

        var baseSettings = settings.base
        baseSettings["MACOSX_DEPLOYMENT_TARGET"] = "15.0"

        let settings = Settings.settings(
            base: baseSettings,
            configurations: [
                .debug(
                    name: "Debug",
                    settings: debugSettings,
                    xcconfig: nil
                ),
                .release(
                    name: "Release",
                    settings: releaseSettings,
                    xcconfig: nil
                ),
            ]
        )

        let destinations: Destinations =
            switch product {
            case .framework, .staticFramework, .staticLibrary: destinations
            default: [.mac]
            }

        let deploymentTargets: DeploymentTargets =
            switch product {
            case .framework, .staticFramework, .staticLibrary: deploymentTargets
            default: .macOS("15.0")
            }

        let excludedFiles = ["AGENTS.md", "*.docc", "*.docc/**"] + (self == .rosalind ? ["Proto/*.proto"] : [])

        return .target(
            name: name,
            destinations: destinations,
            product: product,
            bundleId: "dev.tuist.\(name)",
            deploymentTargets: deploymentTargets,
            infoPlist: .default,
            sources: self == .swifterPMCore && product == .unitTests ? [
                "swifterpm/Tests/swifterpmTests/NativeRegistryAuthenticationTests.swift",
                "swifterpm/Tests/swifterpmTests/KeychainAuthorizationTests.swift",
                "swifterpm/Tests/swifterpmTests/NetrcTests.swift",
                "swifterpm/Tests/swifterpmTests/ManifestCacheTests.swift",
                "swifterpm/Tests/swifterpmTests/ManifestTests.swift",
                "swifterpm/Tests/swifterpmTests/ManifestEnvironmentFingerprintTests.swift",
                "swifterpm/Tests/swifterpmTests/PackageInfoCacheTests.swift",
                "swifterpm/Tests/swifterpmTests/RegistryTests.swift",
                "swifterpm/Tests/swifterpmTests/SupportTests.swift",
                "swifterpm/Tests/swifterpmTests/NativeWorkspaceTests.swift",
                "swifterpm/Tests/swifterpmTests/RestoreTests.swift",
                "swifterpm/Tests/swifterpmTests/ResolveTests.swift",
                "swifterpm/Tests/swifterpmTests/FileSystemSupportTests.swift",
                "swifterpm/Tests/swifterpmTests/CertificateTrustTests.swift",
                "swifterpm/Tests/swifterpmTests/HTTPClientTests.swift",
                "swifterpm/Tests/swifterpmTests/GitHubTests.swift",
                "swifterpm/Tests/swifterpmTests/GitLabTests.swift",
                "swifterpm/Tests/swifterpmTests/TestSupport.swift",
                "swifterpm/Tests/swifterpmTests/LocalHTTPServer.swift",
            ] : nil,
            resources: self == .bazelCommand && product == .unitTests
                ? [.folderReference(path: "cli/Tests/Fixtures/JUnitIdentity")] : nil,
            buildableFolders: self == .swifterPMCore && product == .unitTests ? [] : [
                .folder(
                    buildableFolderPath,
                    exceptions: [.exception(excluded: excludedFiles)]
                ),
            ],
            dependencies: dependencies,
            settings: settings,
            metadata: .metadata(tags: tags)
        )
    }

    fileprivate var settings: Settings {
        switch self {
        case .tuist:
            return .settings(
                base: [
                    "LD_RUNPATH_SEARCH_PATHS": "$(FRAMEWORK_SEARCH_PATHS)",
                ],
                configurations: [
                    .debug(name: "Debug", settings: [:], xcconfig: nil),
                    .release(name: "Release", settings: [:], xcconfig: nil),
                ]
            )
        case .projectDescription, .projectAutomation:
            return .settings(
                base: ["BUILD_LIBRARY_FOR_DISTRIBUTION": "YES"],
                configurations: [
                    .debug(
                        name: "Debug",
                        settings: [:],
                        xcconfig: nil
                    ),
                    .release(
                        name: "Release",
                        settings: [:],
                        xcconfig: nil
                    ),
                ]
            )
        default:
            return .settings(
                configurations: [
                    .debug(
                        name: "Debug",
                        settings: ["SWIFT_ACTIVE_COMPILATION_CONDITIONS": "$(inherited) MOCKING"],
                        xcconfig: nil
                    ),
                    .release(
                        name: "Release",

                        settings: [:],
                        xcconfig: nil
                    ),
                ]
            )
        }
    }
}
