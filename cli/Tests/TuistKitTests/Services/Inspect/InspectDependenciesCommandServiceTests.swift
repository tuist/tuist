import Foundation
import Mockable
import Path
import Testing
import TuistAlert
import TuistConfig
import TuistConfigLoader
import TuistCore
import TuistGenerator
import TuistLoader
import TuistNooraExtension
import TuistNooraTesting
import TuistSupport
import TuistTesting
import XcodeGraph

import TestCoverageAttribution
@testable import TuistInspectCommand
@testable import TuistKit

@Suite(.coverageAttribution)
struct InspectDependenciesCommandServiceTests {
    private let configLoader: MockConfigLoading
    private let generatorFactory: MockGeneratorFactorying
    private let targetScanner: MockTargetImportsScanning
    private let subject: InspectDependenciesCommandService
    private let generator: MockGenerating

    init() throws {
        configLoader = MockConfigLoading()
        generatorFactory = MockGeneratorFactorying()
        targetScanner = MockTargetImportsScanning()
        generator = MockGenerating()
        subject = InspectDependenciesCommandService(
            generatorFactory: generatorFactory,
            configLoader: configLoader,
            graphImportsLinter: GraphImportsLinter(targetScanner: targetScanner)
        )
    }

    @Test(arguments: [
        ([], DependencyInspectionOutputFormat.text),
        (["--output", "summary"], .summary),
        (["--output", "json"], .json),
        (["--json"], .json),
        (["--output", "summary", "--json"], .json),
    ])
    func commandSelectsOutputFormat(arguments: [String], expectedOutput: DependencyInspectionOutputFormat) throws {
        let command = try InspectDependenciesCommand.parse(arguments)

        #expect((command.json ? DependencyInspectionOutputFormat.json : command.output) == expectedOutput)
    }

    @Test
    func jsonOutputGoesThroughNoora() throws {
        let command = try InspectCommand.parseAsRoot(["dependencies", "--json"])

        let nooraReadyCommand = try #require(command as? NooraReadyCommand)
        #expect(nooraReadyCommand.jsonThroughNoora)
        #expect((command as? InspectDependenciesCommand)?.json == true)
    }

    private func xcframeworkDependency(moduleName: String) throws -> GraphDependency {
        .testXCFramework(
            path: try AbsolutePath(validating: "/dependencies/\(moduleName).xcframework"),
            infoPlist: .test(libraries: [
                .test(
                    path: try RelativePath(validating: "ios-arm64/\(moduleName).framework"),
                    architectures: [.arm64]
                ),
            ])
        )
    }

    // MARK: - Both Checks Tests

    @Test
    func runWithBothChecksFailsOnImplicitIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(implicit: [.init(
                target: app.productName,
                dependencies: [framework.productName]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant])
        }
    }

    @Test
    func runWithBothChecksReportsBothIssuesWhenBothFound() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let featureA = Target.test(name: "FeatureA", product: .framework)
        let sharedCore = Target.test(name: "SharedCore", product: .framework)
        let unusedFramework = Target.test(name: "UnusedFramework", product: .framework)
        let project = Project.test(path: path, targets: [app, featureA, sharedCore, unusedFramework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): Set([
                    .target(name: featureA.name, path: path),
                    .target(name: unusedFramework.name, path: path),
                ]),
                .target(name: featureA.name, path: path): Set([
                    .target(name: sharedCore.name, path: path),
                ]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["FeatureA", "SharedCore"]))
        given(targetScanner).imports(for: .value(featureA), unreachableModules: .any).willReturn(Set(["SharedCore"]))
        given(targetScanner).imports(for: .value(sharedCore), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(unusedFramework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(
                implicit: [.init(target: app.productName, dependencies: [sharedCore.productName])],
                redundant: [.init(target: app.productName, dependencies: [unusedFramework.productName])]
            )
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant])
        }
    }

    @Test(.withMockedNoora)
    func runWithBothChecksOutputsJSONGroupedByTarget() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let feature = Target.test(name: "Feature", product: .framework)
        let sharedCore = Target.test(name: "SharedCore", product: .framework)
        let unusedFramework = Target.test(name: "UnusedFramework", product: .framework)
        let project = Project.test(path: path, targets: [app, feature, sharedCore, unusedFramework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): Set([
                    .target(name: feature.name, path: path),
                    .target(name: unusedFramework.name, path: path),
                ]),
                .target(name: feature.name, path: path): Set([
                    .target(name: sharedCore.name, path: path),
                ]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Feature", "SharedCore"]))
        given(targetScanner).imports(for: .value(feature), unreachableModules: .any).willReturn(Set(["SharedCore"]))
        given(targetScanner).imports(for: .value(sharedCore), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(unusedFramework), unreachableModules: .any).willReturn(Set([]))

        // When
        await #expect(throws: DependencyInspectionFormattedIssuesFoundError()) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant], output: .json)
        }

        // Then
        #expect(ui().contains(
            """
            [
              {
                "implicit" : [
                  "SharedCore"
                ],
                "redundant" : [
                  "UnusedFramework"
                ],
                "target" : "App"
              }
            ]
            """
        ))
    }

    @Test(.withMockedNoora)
    func runImplicitOnlyOutputsJSONWithoutRedundantKey() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When
        await #expect(throws: DependencyInspectionFormattedIssuesFoundError()) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit], output: .json)
        }

        // Then
        #expect(ui().contains("\"implicit\""))
        #expect(!ui().contains("\"redundant\""))
    }

    @Test(.withMockedNoora)
    func runWithNoIssuesOutputsEmptyJSONArray() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit], output: .json)

        // Then
        #expect(ui().contains("[\n\n]"))
    }

    @Test(.withMockedNoora)
    func runWithBothChecksOutputsSummaryGroupedByTarget() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let feature = Target.test(name: "Feature", product: .framework)
        let sharedCore = Target.test(name: "SharedCore", product: .framework)
        let unusedFramework = Target.test(name: "UnusedFramework", product: .framework)
        let project = Project.test(path: path, targets: [app, feature, sharedCore, unusedFramework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): Set([
                    .target(name: feature.name, path: path),
                    .target(name: unusedFramework.name, path: path),
                ]),
                .target(name: feature.name, path: path): Set([
                    .target(name: sharedCore.name, path: path),
                ]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Feature", "SharedCore"]))
        given(targetScanner).imports(for: .value(feature), unreachableModules: .any).willReturn(Set(["SharedCore"]))
        given(targetScanner).imports(for: .value(sharedCore), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(unusedFramework), unreachableModules: .any).willReturn(Set([]))

        // When
        await #expect(throws: DependencyInspectionFormattedIssuesFoundError()) {
            try await subject.run(
                path: path.pathString,
                inspectionTypes: [.implicit, .redundant],
                output: .summary
            )
        }

        // Then
        #expect(ui().contains(
            """
            App:
              implicit: SharedCore
              redundant: UnusedFramework
            """
        ))
    }

    @Test(.withMockedNoora)
    func runImplicitOnlyOutputsSummaryWithoutRedundantLine() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When
        await #expect(throws: DependencyInspectionFormattedIssuesFoundError()) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit], output: .summary)
        }

        // Then
        #expect(ui().contains("App:\n  implicit: Framework"))
        #expect(!ui().contains("redundant:"))
    }

    @Test(.withMockedNoora)
    func runWithNoIssuesOutputsEmptySummaryMessage() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit], output: .summary)

        // Then
        #expect(ui().contains("No dependency issues found."))
    }

    @Test
    func runWithNoIssuesReportsSuccessAlertInTextMode() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))
        let alertController = AlertController()

        // When
        try await AlertController.$current.withValue(alertController) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit], output: .text)
        }

        // Then
        let success = try #require(alertController.success().last)
        #expect(success.message.plain() == "We did not find any dependency issues in your project (checked: implicit).")
    }

    @Test
    func runWithBothChecksFailsOnRedundantIssuesAfterImplicitPasses() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let extraFramework = Target.test(name: "ExtraFramework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework, extraFramework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): Set([
                    .target(name: framework.name, path: path),
                    .target(name: extraFramework.name, path: path),
                ]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(extraFramework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(redundant: [.init(
                target: app.productName,
                dependencies: [extraFramework.productName]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant])
        }
    }

    @Test
    func runWithBothChecksSucceedsWhenNoIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [.target(name: app.name, path: path): Set([.target(name: framework.name, path: path)])]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant])
    }

    @Test
    func graphLoadedOnce() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [.target(name: app.name, path: path): Set([.target(name: framework.name, path: path)])]
        )

        final class LoadCounter {
            var count = 0
        }
        let loadCounter = LoadCounter()

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willProduce { _, _ in
            loadCounter.count += 1
            return graph
        }
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit, .redundant])

        // Then
        #expect(loadCounter.count == 1, "Graph should be loaded exactly once")
    }

    // MARK: - Implicit Check Only Tests

    @Test
    func runImplicitOnlyThrowsErrorWhenThereAreIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(path: path, projects: [path: project])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(implicit: [.init(
                target: app.productName,
                dependencies: [framework.productName]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit])
        }
    }

    @Test
    func runImplicitOnlyWhenTransitiveLocalDependencyIsImplicitlyImported() async throws {
        // Given
        let config = Tuist.test()

        let path = try AbsolutePath(validating: "/project")
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])

        let packageTarget = Target.test(name: "PackageTarget", product: .app)
        let packageTargetPath = try AbsolutePath(validating: "/p")
        let packageTargetProject = Project.test(path: packageTargetPath, targets: [packageTarget], type: .external(hash: "hash"))

        let testTarget = Target.test(name: "TestTarget", product: .app)
        let testTargetPath = try AbsolutePath(validating: "/a")
        let testTargetProject = Project.test(path: testTargetPath, targets: [testTarget])

        let testTargetDependency = Target.test(name: "TestTargetDependency", product: .app)
        let testTargetDependencyPath = try AbsolutePath(validating: "/b")
        let testTargetDependencyProject = Project.test(path: testTargetDependencyPath, targets: [testTargetDependency])

        let graph = Graph.test(
            path: path,
            projects: [
                path: project,
                testTargetPath: testTargetProject,
                testTargetDependencyPath: testTargetDependencyProject,
                packageTargetPath: packageTargetProject,
            ],
            dependencies: [
                .target(name: "App", path: path): [
                    .target(name: "PackageTarget", path: packageTargetPath),
                    .target(name: "TestTarget", path: testTargetPath),
                ],
                .target(name: "TestTarget", path: testTargetPath): [
                    .target(name: "TestTargetDependency", path: testTargetDependencyPath),
                ],
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["TestTargetDependency"]))
        given(targetScanner).imports(for: .value(testTarget), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(testTargetDependency), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(implicit: [.init(
                target: "App",
                dependencies: ["TestTargetDependency"]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit])
        }
    }

    @Test
    func runImplicitOnlyWhenXCFrameworkFromSPMPackageIsImplicitlyImported() async throws {
        // Given
        let config = Tuist.test()

        let path = try AbsolutePath(validating: "/project")
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])

        let packageTarget = Target.test(name: "PackageTarget", product: .staticFramework)
        let packageTargetPath = try AbsolutePath(validating: "/spm/Package")
        let packageProject = Project.test(path: packageTargetPath, targets: [packageTarget], type: .external(hash: "hash"))
        let binaryDependency = try xcframeworkDependency(moduleName: "BinaryKit")

        let graph = Graph.test(
            path: path,
            projects: [
                path: project,
                packageTargetPath: packageProject,
            ],
            dependencies: [
                .target(name: "PackageTarget", path: packageTargetPath): [
                    binaryDependency,
                ],
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["BinaryKit"]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(implicit: [.init(
                target: "App",
                dependencies: ["BinaryKit"]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.implicit])
        }
    }

    @Test
    func runImplicitOnlyTreatsDirectXCFrameworkDependencyAsExplicitAndReachable() async throws {
        // Given
        let config = Tuist.test()

        let path = try AbsolutePath(validating: "/project")
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])
        let binaryDependency = try xcframeworkDependency(moduleName: "BinaryKit")

        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: "App", path: path): [
                    binaryDependency,
                ],
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["BinaryKit"]))

        // When
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit])

        // Then
        verify(targetScanner)
            .imports(for: .value(app), unreachableModules: .value(["App"]))
            .called(1)
    }

    @Test
    func runImplicitOnlyDoesntThrowErrorsWhenThereAreNoIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [.target(name: app.name, path: path): Set([.target(name: framework.name, path: path)])]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit])
    }

    // MARK: - Redundant Check Only Tests

    @Test
    func runRedundantOnlyThrowsErrorWhenThereAreIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let extraFramework = Target.test(name: "ExtraFramework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework, extraFramework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [
                .target(name: app.name, path: path): Set([
                    .target(name: framework.name, path: path),
                    .target(name: extraFramework.name, path: path),
                ]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(extraFramework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(redundant: [.init(
                target: app.productName,
                dependencies: [extraFramework.productName]
            )])
        ) {
            try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
        }
    }

    @Test
    func runRedundantOnlyRespectsIgnoreTags() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test(
            inspectOptions: .init(
                redundantDependencies: .init(ignoreTagsMatching: ["IgnoreTag"])
            )
        )
        let app = Target.test(name: "App", product: .app, metadata: .metadata(tags: ["IgnoreTag"]))
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [.target(name: app.name, path: path): Set([.target(name: framework.name, path: path)])]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntThrowErrorsWhenThereAreNoIssues() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let project = Project.test(path: path, targets: [app, framework])
        let graph = Graph.test(
            path: path,
            projects: [path: project],
            dependencies: [.target(name: app.name, path: path): Set([.target(name: framework.name, path: path)])]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["Framework"]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    // MARK: - Redundant Check: Special Product Types

    @Test
    func runRedundantOnlyDoesntFlagMacOSEmbeddedProductDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let mainApp = Target.test(name: "MainApp", destinations: .macOS, product: .app)
        let innerApp = Target.test(name: "InnerApp", destinations: .macOS, product: .app)
        let innerCLI = Target.test(name: "InnerCLI", destinations: .macOS, product: .commandLineTool)
        let innerSystemExtension = Target.test(name: "InnerSystemExtension", destinations: .macOS, product: .systemExtension)
        let innerXPC = Target.test(name: "InnerXPC", destinations: .macOS, product: .xpc)
        let project = Project.test(
            path: path,
            targets: [mainApp, innerApp, innerCLI, innerSystemExtension, innerXPC]
        )
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: mainApp.name, path: project.path): [
                .target(name: innerApp.name, path: project.path),
                .target(name: innerCLI.name, path: project.path),
                .target(name: innerSystemExtension.name, path: project.path),
                .target(name: innerXPC.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any).willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(mainApp), reachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(innerApp), reachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(innerCLI), reachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(innerSystemExtension), reachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(innerXPC), reachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagExternalPackageTargets() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(path: path, targets: [app])
        let testTarget = Target.test(name: "PackageTarget", product: .app)
        let externalTargetDependency = Target.test(name: "PackageTargetDependency", product: .app)
        let externalProject = Project.test(
            path: path,
            targets: [testTarget, externalTargetDependency],
            type: .external(hash: "hash")
        )
        let graph = Graph.test(
            path: path,
            projects: [path: project, "/a": externalProject],
            dependencies: [
                GraphDependency.target(name: "App", path: path): Set([
                    GraphDependency.target(name: "PackageTarget", path: "/a"),
                ]),
                GraphDependency
                    .target(
                        name: "PackageTarget",
                        path: "/a"
                    ): Set([GraphDependency.target(name: "PackageTargetDependency", path: "/a")]),
            ]
        )

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagBundleDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let bundleFramework = Target.test(
            name: "Core_Framework",
            product: .bundle,
            bundleId: "framework.generated.resources"
        )

        let framework = Target.test(
            name: "Framework",
            product: .framework,
            dependencies: [TargetDependency.target(name: "Core_Framework")]
        )
        let project = Project.test(path: path, targets: [bundleFramework, framework])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: framework.name, path: project.path): [
                .target(name: bundleFramework.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(bundleFramework), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagTestTargetDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()
        let app = Target.test(name: "App", product: .app)
        let unitTests = Target.test(
            name: "AppTests",
            product: .unitTests,
            dependencies: [TargetDependency.target(name: "App")]
        )
        let uiTests = Target.test(
            name: "AppUITests",
            product: .uiTests,
            dependencies: [TargetDependency.target(name: "App")]
        )

        let project = Project.test(path: path, targets: [app, unitTests, uiTests])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: unitTests.name, path: project.path): [
                .target(name: app.name, path: project.path),
            ],
            .target(name: uiTests.name, path: project.path): [
                .target(name: app.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(unitTests), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(uiTests), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagAppExtensions() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let stickerPackExtension = Target.test(name: "StickerPackExtension", product: .stickerPackExtension)
        let appIntentExtension = Target.test(name: "AppIntentExtension", product: .extensionKitExtension)
        let messageExtension = Target.test(name: "MessageExtension", product: .messagesExtension)

        let app = Target.test(
            name: "App",
            product: .app,
            dependencies: [
                TargetDependency.target(name: "AppExtension"),
                TargetDependency.target(name: "StickerPackExtension"),
                TargetDependency.target(name: "AppIntentExtension"),
                TargetDependency.target(name: "MessageExtension"),
            ]
        )
        let project = Project.test(
            path: path,
            targets: [appExtension, stickerPackExtension, appIntentExtension, messageExtension, app]
        )
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: app.name, path: project.path): [
                .target(name: appExtension.name, path: project.path),
                .target(name: stickerPackExtension.name, path: project.path),
                .target(name: appIntentExtension.name, path: project.path),
                .target(name: messageExtension.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(appExtension), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(stickerPackExtension), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(appIntentExtension), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(messageExtension), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagWatchAppDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let watch2Extension = Target.test(name: "Watch2Extension", product: .watch2Extension)
        let watch2App = Target.test(
            name: "Watch2App",
            product: .watch2App,
            dependencies: [TargetDependency.target(name: "Watch2Extension")]
        )
        let app = Target.test(
            name: "App",
            product: .app,
            dependencies: [TargetDependency.target(name: "Watch2App")]
        )

        let project = Project.test(path: path, targets: [watch2Extension, watch2App, app])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: app.name, path: project.path): [
                .target(name: watch2App.name, path: project.path),
            ],
            .target(name: watch2App.name, path: project.path): [
                .target(name: watch2Extension.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(watch2Extension), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(watch2App), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagModernWatchAppDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let watchApp = Target.test(name: "WatchApp", destinations: .watchOS, product: .app)
        let app = Target.test(
            name: "App",
            product: .app,
            dependencies: [TargetDependency.target(name: "WatchApp")]
        )

        let project = Project.test(path: path, targets: [watchApp, app])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: app.name, path: project.path): [
                .target(name: watchApp.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(watchApp), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runRedundantOnlyDoesntFlagModernWatchAppDependenciesForWatch2AppContainerHost() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let watchApp = Target.test(name: "WatchApp", destinations: .watchOS, product: .app)
        let containerApp = Target.test(
            name: "ContainerApp",
            product: .watch2AppContainer,
            dependencies: [TargetDependency.target(name: "WatchApp")]
        )

        let project = Project.test(path: path, targets: [watchApp, containerApp])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: containerApp.name, path: project.path): [
                .target(name: watchApp.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(watchApp), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(containerApp), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    @Test
    func runImplicitOnlyDoesntFlagDeclaredModernWatchAppDependency() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let watchApp = Target.test(name: "WatchApp", destinations: .watchOS, product: .app)
        let app = Target.test(
            name: "App",
            product: .app,
            dependencies: [TargetDependency.target(name: "WatchApp")]
        )

        let project = Project.test(path: path, targets: [watchApp, app])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: app.name, path: project.path): [
                .target(name: watchApp.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(watchApp), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(app), unreachableModules: .any).willReturn(Set(["WatchApp"]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.implicit])
    }

    @Test
    func runRedundantOnlyDoesntFlagMacroDependencies() async throws {
        // Given
        let path = try AbsolutePath(validating: "/project")
        let config = Tuist.test()

        let macro = Target.test(name: "MyMacro", product: .macro)
        let framework = Target.test(
            name: "Framework",
            product: .framework,
            dependencies: [TargetDependency.target(name: "MyMacro")]
        )
        let project = Project.test(path: path, targets: [framework, macro])
        let graph = Graph.test(path: path, projects: [path: project], dependencies: [
            .target(name: framework.name, path: project.path): [
                .target(name: macro.name, path: project.path),
            ],
        ])

        given(configLoader).loadConfig(path: .value(path)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(path), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(framework), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(macro), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: path.pathString, inspectionTypes: [.redundant])
    }

    // MARK: - Redundant Check: Cross-Project Dependencies

    @Test
    func runRedundantOnlyThrowsErrorForCrossProjectRedundantDependency() async throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/project")
        let libraryPath = try AbsolutePath(validating: "/library")
        let config = Tuist.test()

        let uiComponent = Target.test(name: "UIComponent", product: .framework)
        let libraryProject = Project.test(path: libraryPath, targets: [uiComponent])

        let feature = Target.test(
            name: "Feature",
            product: .framework,
            dependencies: [TargetDependency.project(target: "UIComponent", path: libraryPath)]
        )
        let mainProject = Project.test(path: projectPath, targets: [feature])

        let graph = Graph.test(
            path: projectPath,
            projects: [projectPath: mainProject, libraryPath: libraryProject],
            dependencies: [
                .target(name: feature.name, path: projectPath): [
                    .target(name: uiComponent.name, path: libraryPath),
                ],
            ]
        )

        given(configLoader).loadConfig(path: .value(projectPath)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(projectPath), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(feature), unreachableModules: .any).willReturn(Set([]))
        given(targetScanner).imports(for: .value(uiComponent), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        await #expect(
            throws: InspectImportsServiceError.issuesFound(
                redundant: [.init(target: feature.productName, dependencies: [uiComponent.productName])]
            )
        ) {
            try await subject.run(path: projectPath.pathString, inspectionTypes: [.redundant])
        }
    }

    @Test
    func runRedundantOnlyDoesntFlagCrossProjectDependenciesWhenImported() async throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/project")
        let libraryPath = try AbsolutePath(validating: "/library")
        let config = Tuist.test()

        let uiComponent = Target.test(name: "UIComponent", product: .framework)
        let libraryProject = Project.test(path: libraryPath, targets: [uiComponent])

        let feature = Target.test(
            name: "Feature",
            product: .framework,
            dependencies: [TargetDependency.project(target: "UIComponent", path: libraryPath)]
        )
        let mainProject = Project.test(path: projectPath, targets: [feature])

        let graph = Graph.test(
            path: projectPath,
            projects: [projectPath: mainProject, libraryPath: libraryProject],
            dependencies: [
                .target(name: feature.name, path: projectPath): [
                    .target(name: uiComponent.name, path: libraryPath),
                ],
            ]
        )

        given(configLoader).loadConfig(path: .value(projectPath)).willReturn(config)
        given(generatorFactory).defaultGenerator(config: .value(config), includedTargets: .any, coverage: .any)
            .willReturn(generator)
        given(generator).load(path: .value(projectPath), options: .any).willReturn(graph)
        given(targetScanner).imports(for: .value(feature), unreachableModules: .any).willReturn(Set(["UIComponent"]))
        given(targetScanner).imports(for: .value(uiComponent), unreachableModules: .any).willReturn(Set([]))

        // When / Then
        try await subject.run(path: projectPath.pathString, inspectionTypes: [.redundant])
    }
}
