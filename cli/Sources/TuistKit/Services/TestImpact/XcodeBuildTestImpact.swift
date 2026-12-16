import FileSystem
import Foundation
import Path
import TuistAlert
import TuistConfig
import TuistCore
import TuistEnvironment
import TuistLogging
import TuistServer
import XcodeGraph
import XcodeGraphMapper

/// Coverage-based test selection for `tuist xcodebuild test` and `build-for-testing`, which run Xcode
/// projects Tuist doesn't generate. There is no generation to prune modules from and no module hashing,
/// so every test target of the scheme is left to decide: the targets come from the project itself
/// (XcodeGraphMapper), the server decides as it does for `tuist test`, and the caller applies the skip
/// list to xcodebuild (`-skip-testing:Module` for modules with nothing selected, TestCoverageAttribution's
/// skip file for single tests).
struct XcodeBuildTestImpact {
    /// What selection decided, and among which of the scheme's test targets.
    struct Decision {
        let outcome: TestImpactOutcome
        /// The test targets the run would test without selection, after the caller's `-only-testing`
        /// and `-skip-testing`.
        let testTargets: [String]
    }

    private let xcodeGraphMapper: XcodeGraphMapping
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let makeSelector: @Sendable (TestImpactSelector.Invocation) -> TestImpactSelector

    init(
        xcodeGraphMapper: XcodeGraphMapping = XcodeGraphMapper(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        makeSelector: @escaping @Sendable (TestImpactSelector.Invocation) -> TestImpactSelector = {
            TestImpactSelector(invocation: $0)
        }
    ) {
        self.xcodeGraphMapper = xcodeGraphMapper
        self.serverEnvironmentService = serverEnvironmentService
        self.makeSelector = makeSelector
    }

    /// Asks the server which tests of the scheme's test targets run, nil when the run doesn't select:
    /// selective testing is off, the project doesn't use the coverage strategy, the run is local and
    /// local selection isn't on, the project has no Tuist handle, or there is no scheme to scope the
    /// baseline with. Like the selector, it never fails the run.
    /// - Parameters:
    ///   - arguments: The caller's xcodebuild arguments: their `-scheme`, `-testPlan`, `-destination`,
    ///     `-only-testing` and `-skip-testing` scope the selection.
    ///   - projectPath: The `-workspace` or `-project`, or the directory holding one.
    ///   - selectiveTesting: False when the caller turned selective testing off (`--no-selective-testing`).
    func decide(
        arguments: [String],
        projectPath: AbsolutePath,
        config: Tuist,
        selectiveTesting: Bool
    ) async -> Decision? {
        guard selectiveTesting,
              TestService.selectsTestsByCoverage(config: config),
              TestService.selectsHere(config: config, isCI: Environment.current.isCI, environment: Environment.current.variables),
              let fullHandle = config.fullHandle,
              let scheme = Self.value(for: "-scheme", in: arguments),
              let serverURL = try? serverEnvironmentService.url(configServerURL: config.url)
        else { return nil }

        let graph: Graph
        do {
            graph = try await xcodeGraphMapper.map(at: projectPath)
        } catch {
            AlertController.current.warning(.alert(
                "Coverage-based test selection is unavailable, running every test: the project couldn't be read: \(error.localizedDescription)"
            ))
            return nil
        }

        let testPlan = Self.value(for: "-testPlan", in: arguments)
        let targets = Self.testTargets(
            graph: graph,
            scheme: scheme,
            testPlan: testPlan,
            onlyTesting: XcodeBuildTestCommandService.testIdentifiers(for: "-only-testing", in: arguments),
            skipTesting: XcodeBuildTestCommandService.testIdentifiers(for: "-skip-testing", in: arguments)
        )
        let destination = Self.value(for: "-destination", in: arguments)
        let platform = destination.flatMap(XcodeGraph.Platform.init(xcodebuildDestination:))
            ?? Self.sharedPlatform(of: targets)
        let selector = makeSelector(TestImpactSelector.Invocation(
            fullHandle: fullHandle,
            serverURL: serverURL,
            path: ["xcodeproj", "xcworkspace"].contains(projectPath.extension) ? projectPath.parentDirectory : projectPath,
            scheme: scheme,
            testPlan: testPlan,
            destination: destination,
            platform: platform,
            coverage: UploadResultBundleService.uploadsCoverage(config: config),
            trackedFiles: config.testInsights.selectiveTesting?.trackedFiles ?? [],
            coveragePaths: config.testInsights.coverage.paths
        ))
        let affectedModules = TestImpactAffectedModules(graph: graph)
        _ = await selector.decide(
            modules: Set(targets.map(\.name)).sorted(),
            skippedModules: [],
            platform: platform?.rawValue,
            packageDirectories: CoveragePaths.localPackageDirectories(graph: graph),
            affectedModules: { affectedModules.affectedModules(path: $0) }
        )
        guard let outcome = await selector.outcome else { return nil }
        return Decision(outcome: outcome, testTargets: targets.map(\.name))
    }

    /// The unit and UI test targets the scheme tests: the test plan's when the scheme has test plans
    /// (`-testPlan`, else the default one), its testables otherwise, leaving out skipped ones. The
    /// caller's `-only-testing` keeps the modules it names, and a `-skip-testing` of a whole module
    /// drops it, so the selection decides among the tests the caller asked for.
    static func testTargets(
        graph: Graph,
        scheme schemeName: String,
        testPlan: String?,
        onlyTesting: [String],
        skipTesting: [String]
    ) -> [Target] {
        let graphTraverser = GraphTraverser(graph: graph)
        guard let testAction = graphTraverser.schemes().first(where: { $0.name == schemeName })?.testAction else { return [] }
        let testables: [TestableTarget]
        if let testPlans = testAction.testPlans, !testPlans.isEmpty {
            let plan = testPlan.flatMap { name in testPlans.first { $0.name == name } }
                ?? testPlans.first(where: \.isDefault)
                ?? testPlans[0]
            testables = plan.testTargets
        } else {
            testables = testAction.targets
        }
        let targets = testables
            .filter { !$0.isSkipped }
            .compactMap { graphTraverser.target(path: $0.target.projectPath, name: $0.target.name)?.target }
            .filter { $0.product == .unitTests || $0.product == .uiTests }
        let requested = Set(requestedModules(targets.map(\.name), onlyTesting: onlyTesting, skipTesting: skipTesting))
        return targets.filter { requested.contains($0.name) }
    }

    /// The `modules` an xcodebuild invocation tests given its `-only-testing` and `-skip-testing`: the
    /// modules `-only-testing` names, if any, minus those `-skip-testing` skips whole.
    static func requestedModules(_ modules: [String], onlyTesting: [String], skipTesting: [String]) -> [String] {
        let onlyModules = Set(onlyTesting.compactMap { $0.split(separator: "/").first.map(String.init) })
        let skippedModules = Set(skipTesting.filter { !$0.contains("/") })
        return modules.filter { (onlyModules.isEmpty || onlyModules.contains($0)) && !skippedModules.contains($0) }
    }

    /// The one platform every target supports, nil when they don't share exactly one.
    private static func sharedPlatform(of targets: [Target]) -> XcodeGraph.Platform? {
        guard let first = targets.first else { return nil }
        let shared = targets.dropFirst().reduce(first.supportedPlatforms) { $0.intersection($1.supportedPlatforms) }
        return shared.count == 1 ? shared.first : nil
    }

    private static func value(for option: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}
