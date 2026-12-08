import FileSystem
import FileSystemTesting
import Foundation
import Path
import TestCoverageAttribution
import Testing
import TuistCore
import TuistTesting
import XcodeGraph
@testable import TuistGenerator

@Suite(.coverageAttribution)
struct CachedModulesDebuggingGraphMapperTests {
    private let subject = CachedModulesDebuggingGraphMapper()

    @Test(.inTemporaryDirectory)
    func map_configuresRunAndTestActionsThatUseCachedModules() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let originalLLDBInitFile = projectPath.appending(components: "Debugger", "custom.lldbinit")
        let cachedFrameworkPath = projectPath.appending(
            components: ".tuist-cache", "hash", "Feature.xcframework"
        )
        let cachedUIFrameworkPath = projectPath.appending(
            components: ".tuist-cache", "ui-hash", "UIFeature.xcframework"
        )
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let uiTests = Target.test(name: "AppUITests", product: .uiTests)
        let feature = Target.test(name: "Feature", product: .framework)
        let uiFeature = Target.test(name: "UIFeature", product: .framework)
        let scheme = Scheme.test(
            name: "App Scheme",
            buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            testAction: TestAction.test(
                targets: [
                    TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests")),
                    TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppUITests")),
                ]
            ),
            runAction: RunAction.test(
                customLLDBInitFile: originalLLDBInitFile,
                executable: TargetReference(projectPath: projectPath, name: "App")
            )
        )
        let project = Project.test(
            path: projectPath,
            sourceRootPath: projectPath,
            targets: [app, tests, uiTests, feature, uiFeature],
            schemes: [scheme]
        )
        let cachedFramework = GraphDependency.testXCFramework(path: cachedFrameworkPath, linking: .dynamic)
        let cachedUIFramework = GraphDependency.testXCFramework(path: cachedUIFrameworkPath, linking: .dynamic)
        let workspace = Workspace.test(path: projectPath, projects: [projectPath], schemes: [scheme])
        let sourceGraph = Graph.test(
            workspace: workspace,
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "AppTests", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "AppUITests", path: projectPath): [.target(name: "UIFeature", path: projectPath)],
                .target(name: "Feature", path: projectPath): [],
                .target(name: "UIFeature", path: projectPath): [],
            ]
        )
        let cachedGraph = Graph.test(
            workspace: workspace,
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [cachedFramework],
                .target(name: "AppTests", path: projectPath): [cachedFramework],
                .target(name: "AppUITests", path: projectPath): [cachedUIFramework],
                cachedFramework: [],
                cachedUIFramework: [],
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = sourceGraph

        let (mappedGraph, sideEffects, _) = try await subject.map(
            graph: cachedGraph,
            environment: environment
        )

        let mappedScheme = try #require(mappedGraph.projects[projectPath]?.schemes.first)
        let runAction = try #require(mappedScheme.runAction)
        let testAction = try #require(mappedScheme.testAction)
        #expect(runAction.preActions.first?.title == "Update Tuist cache debugger settings")
        #expect(testAction.preActions.first?.title == "Update Tuist cache debugger settings")
        #expect(runAction.preActions.first?.target?.name == "App")
        #expect(testAction.preActions.first?.target?.name == "AppTests")
        #expect(runAction.customLLDBInitFile?.pathString.hasSuffix("-run.lldbinit") == true)
        #expect(testAction.customLLDBInitFile?.pathString.hasSuffix("-test.lldbinit") == true)
        #expect(mappedGraph.workspace.schemes.first?.runAction?.customLLDBInitFile != nil)
        #expect(mappedGraph.workspace.schemes.first?.testAction?.customLLDBInitFile != nil)

        let runFile = try #require(fileDescriptor(at: runAction.customLLDBInitFile, in: sideEffects))
        let runData = try #require(runFile.contents)
        let runContents = try #require(String(data: runData, encoding: .utf8))
        #expect(runContents.contains("command source -s 0 \"\(originalLLDBInitFile.pathString)\""))
        #expect(runContents.contains(cachedFrameworkPath.parentDirectory.pathString))
        #expect(!runContents.contains("symbols.use-swift-explicit-module-loader"))

        let testFile = try #require(fileDescriptor(at: testAction.customLLDBInitFile, in: sideEffects))
        let testData = try #require(testFile.contents)
        let testContents = try #require(String(data: testData, encoding: .utf8))
        #expect(testContents.contains(cachedFrameworkPath.parentDirectory.pathString))
        #expect(testContents.contains(cachedUIFrameworkPath.parentDirectory.pathString))
        #expect(testContents.contains("~/.lldbinit-Xcode"))

        let script = try #require(runAction.preActions.first?.scriptText)
        #expect(script.contains("symbols.cas-path"))
        #expect(script.contains("symbols.cas-plugin-path"))
        #expect(script.contains("symbols.cas-plugin-options"))
        #expect(script.contains("target.swift-framework-search-paths"))
        #expect(script.contains("target.swift-module-search-paths"))
        #expect(script.contains("target.swift-extra-clang-flags"))
        #expect(script.contains("/^sdk"))
        #expect(!script.contains("symbols.use-swift-explicit-module-loader"))
    }

    @Test(.inTemporaryDirectory)
    func map_configuresTestActionsUsingCachedModulesFromTestPlans() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let cachedFrameworkPath = projectPath.appending(
            components: ".tuist-cache", "hash", "Feature.xcframework"
        )
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let feature = Target.test(name: "Feature", product: .framework)
        let testTarget = TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))
        let scheme = Scheme.test(
            testAction: TestAction.test(
                targets: [],
                testPlans: [TestPlan(
                    path: projectPath.appending(component: "App.xctestplan"),
                    testTargets: [testTarget],
                    isDefault: true
                )]
            ),
            runAction: nil
        )
        let project = Project.test(path: projectPath, targets: [tests, feature], schemes: [scheme])
        let cachedFramework = GraphDependency.testXCFramework(path: cachedFrameworkPath, linking: .dynamic)
        let sourceGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "AppTests", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "Feature", path: projectPath): [],
            ]
        )
        let cachedGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "AppTests", path: projectPath): [cachedFramework],
                cachedFramework: [],
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = sourceGraph

        let (mappedGraph, sideEffects, _) = try await subject.map(graph: cachedGraph, environment: environment)

        let testAction = try #require(mappedGraph.projects[projectPath]?.schemes.first?.testAction)
        #expect(testAction.preActions.first?.title == "Update Tuist cache debugger settings")
        #expect(testAction.preActions.first?.target == testTarget.target)
        let testFile = try #require(fileDescriptor(at: testAction.customLLDBInitFile, in: sideEffects))
        let testData = try #require(testFile.contents)
        let testContents = try #require(String(data: testData, encoding: .utf8))
        #expect(testContents.contains(cachedFrameworkPath.parentDirectory.pathString))
    }

    @Test(.inTemporaryDirectory)
    func map_attachesProjectSchemeTestActionToATargetOfTheSchemeProject() async throws {
        let rootPath = try #require(FileSystem.temporaryTestDirectory)
        let appProjectPath = rootPath.appending(component: "App")
        let agentsProjectPath = rootPath.appending(component: "Agents")
        let agentsTests = TargetReference(projectPath: agentsProjectPath, name: "AgentsTests")
        let appTests = TargetReference(projectPath: appProjectPath, name: "AppTests")
        let scheme = Scheme.test(
            name: "App",
            buildAction: nil,
            testAction: TestAction.test(
                targets: [],
                testPlans: [TestPlan(
                    path: appProjectPath.appending(component: "App.xctestplan"),
                    testTargets: [TestableTarget(target: agentsTests), TestableTarget(target: appTests)],
                    isDefault: true
                )]
            ),
            runAction: nil
        )
        let graph = Graph.test(
            workspace: Workspace.test(
                path: rootPath,
                schemes: [Scheme.test(
                    name: "All",
                    buildAction: nil,
                    testAction: scheme.testAction,
                    runAction: nil
                )]
            ),
            projects: [
                appProjectPath: Project.test(
                    path: appProjectPath,
                    sourceRootPath: appProjectPath,
                    targets: [Target.test(name: "AppTests", product: .unitTests)],
                    schemes: [scheme]
                ),
                agentsProjectPath: Project.test(
                    path: agentsProjectPath,
                    sourceRootPath: agentsProjectPath,
                    targets: [Target.test(name: "AgentsTests", product: .unitTests)]
                ),
            ]
        )
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        let (mappedGraph, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let projectTestAction = try #require(mappedGraph.projects[appProjectPath]?.schemes.first?.testAction)
        #expect(projectTestAction.preActions.first?.target == appTests)
        #expect(projectTestAction.customLLDBInitFile?.isDescendant(of: appProjectPath) == true)
        let workspaceTestAction = try #require(mappedGraph.workspace.schemes.first?.testAction)
        #expect(workspaceTestAction.preActions.first?.target == agentsTests)
    }

    @Test(.inTemporaryDirectory)
    func map_attachesProjectSchemeTestActionToABuildTargetWhenItsTestPlanOnlyHasOtherProjectsTargets() async throws {
        let rootPath = try #require(FileSystem.temporaryTestDirectory)
        let appProjectPath = rootPath.appending(component: "App")
        let agentsProjectPath = rootPath.appending(component: "Agents")
        let app = TargetReference(projectPath: appProjectPath, name: "App")
        let scheme = Scheme.test(
            name: "App",
            buildAction: BuildAction(targets: [app]),
            testAction: TestAction.test(
                targets: [],
                testPlans: [TestPlan(
                    path: appProjectPath.appending(component: "App.xctestplan"),
                    testTargets: [TestableTarget(target: TargetReference(projectPath: agentsProjectPath, name: "AgentsTests"))],
                    isDefault: true
                )]
            ),
            runAction: nil
        )
        let graph = Graph.test(
            projects: [
                appProjectPath: Project.test(
                    path: appProjectPath,
                    sourceRootPath: appProjectPath,
                    targets: [Target.test(name: "App", product: .app)],
                    schemes: [scheme]
                ),
                agentsProjectPath: Project.test(
                    path: agentsProjectPath,
                    sourceRootPath: agentsProjectPath,
                    targets: [Target.test(name: "AgentsTests", product: .unitTests)]
                ),
            ]
        )
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        let (mappedGraph, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let testAction = try #require(mappedGraph.projects[appProjectPath]?.schemes.first?.testAction)
        #expect(testAction.preActions.first?.target == app)
    }

    @Test(.inTemporaryDirectory)
    func map_skipsTargetsOfPrunedProjectsInWorkspaceSchemes() async throws {
        let rootPath = try #require(FileSystem.temporaryTestDirectory)
        let sharedProjectPath = rootPath.appending(component: "Shared")
        let prunedProjectPath = rootPath.appending(component: "Mac")
        let sharedTests = TargetReference(projectPath: sharedProjectPath, name: "SharedTests")
        let macTests = TargetReference(projectPath: prunedProjectPath, name: "MacTests")
        let scheme = Scheme.test(
            name: "Mac",
            buildAction: nil,
            testAction: TestAction.test(
                targets: [],
                testPlans: [TestPlan(
                    path: rootPath.appending(component: "Mac.xctestplan"),
                    testTargets: [TestableTarget(target: macTests), TestableTarget(target: sharedTests)],
                    isDefault: true
                )]
            ),
            runAction: RunAction.test(executable: TargetReference(projectPath: prunedProjectPath, name: "Mac"))
        )
        let graph = Graph.test(
            workspace: Workspace.test(path: rootPath, schemes: [scheme]),
            projects: [
                sharedProjectPath: Project.test(
                    path: sharedProjectPath,
                    sourceRootPath: sharedProjectPath,
                    targets: [Target.test(name: "SharedTests", product: .unitTests)]
                ),
            ]
        )
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        let (mappedGraph, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let mappedScheme = try #require(mappedGraph.workspace.schemes.first)
        #expect(mappedScheme.runAction?.preActions.isEmpty == true)
        #expect(mappedScheme.testAction?.preActions.first?.target == sharedTests)
    }

    @Test(.inTemporaryDirectory)
    func map_doesNotConfigureRunActionUsingCachedModulesFromALaterBuildTarget() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let cachedFrameworkPath = projectPath.appending(
            components: ".tuist-cache", "hash", "Feature.xcframework"
        )
        let primaryApp = Target.test(name: "PrimaryApp", product: .app)
        let secondaryApp = Target.test(name: "SecondaryApp", product: .app)
        let feature = Target.test(name: "Feature", product: .framework)
        let scheme = Scheme.test(
            buildAction: BuildAction(targets: [
                TargetReference(projectPath: projectPath, name: "PrimaryApp"),
                TargetReference(projectPath: projectPath, name: "SecondaryApp"),
            ]),
            testAction: nil,
            runAction: RunAction.test(
                executable: nil,
                expandVariableFromTarget: TargetReference(projectPath: projectPath, name: "SecondaryApp")
            )
        )
        let project = Project.test(
            path: projectPath,
            targets: [primaryApp, secondaryApp, feature],
            schemes: [scheme]
        )
        let cachedFramework = GraphDependency.testXCFramework(path: cachedFrameworkPath, linking: .dynamic)
        let sourceGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "PrimaryApp", path: projectPath): [],
                .target(name: "SecondaryApp", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "Feature", path: projectPath): [],
            ]
        )
        let cachedGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "PrimaryApp", path: projectPath): [],
                .target(name: "SecondaryApp", path: projectPath): [cachedFramework],
                cachedFramework: [],
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = sourceGraph

        let (mappedGraph, sideEffects, _) = try await subject.map(graph: cachedGraph, environment: environment)

        #expect(mappedGraph.projects[projectPath]?.schemes.first?.runAction?.customLLDBInitFile == nil)
        #expect(sideEffects.isEmpty)
    }

    @Test(.inTemporaryDirectory)
    func map_doesNotConfigureActionsWhenDebuggerAttachmentIsDisabled() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let cachedFrameworkPath = projectPath.appending(
            components: ".tuist-cache", "hash", "Feature.xcframework"
        )
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let feature = Target.test(name: "Feature", product: .framework)
        let scheme = Scheme.test(
            buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            testAction: TestAction.test(
                targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
                attachDebugger: false
            ),
            runAction: RunAction.test(
                attachDebugger: false,
                executable: TargetReference(projectPath: projectPath, name: "App")
            )
        )
        let project = Project.test(path: projectPath, targets: [app, tests, feature], schemes: [scheme])
        let cachedFramework = GraphDependency.testXCFramework(path: cachedFrameworkPath, linking: .dynamic)
        let sourceGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "AppTests", path: projectPath): [.target(name: "Feature", path: projectPath)],
                .target(name: "Feature", path: projectPath): [],
            ]
        )
        let cachedGraph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [cachedFramework],
                .target(name: "AppTests", path: projectPath): [cachedFramework],
                cachedFramework: [],
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = sourceGraph

        let (mappedGraph, sideEffects, _) = try await subject.map(graph: cachedGraph, environment: environment)

        #expect(mappedGraph == cachedGraph)
        #expect(sideEffects.isEmpty)
    }

    @Test(.inTemporaryDirectory)
    func map_doesNotConfigureSchemesForPrecompiledDependenciesThatWereAlreadyInTheSourceGraph() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let frameworkPath = projectPath.appending(components: "Frameworks", "Vendor.xcframework")
        let app = Target.test(name: "App", product: .app)
        let scheme = Scheme.test(
            buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            testAction: nil,
            runAction: RunAction.test(executable: TargetReference(projectPath: projectPath, name: "App"))
        )
        let project = Project.test(path: projectPath, targets: [app], schemes: [scheme])
        let vendorFramework = GraphDependency.testXCFramework(path: frameworkPath, linking: .dynamic)
        let graph = Graph.test(
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [vendorFramework],
                vendorFramework: [],
            ]
        )
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = graph

        let (mappedGraph, sideEffects, _) = try await subject.map(graph: graph, environment: environment)

        #expect(mappedGraph == graph)
        #expect(sideEffects.isEmpty)
    }

    @Test func map_doesNothingWithoutTheSourceGraph() async throws {
        let graph = Graph.test()

        let (mappedGraph, sideEffects, _) = try await subject.map(
            graph: graph,
            environment: MapperEnvironment()
        )

        #expect(mappedGraph == graph)
        #expect(sideEffects.isEmpty)
    }

    @Test(.inTemporaryDirectory)
    func map_configuresCompilationCachingWithoutReplacedModules() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        for sourceGraph in [nil, graph] {
            var environment = MapperEnvironment()
            environment.initialGraphWithSources = sourceGraph
            let (mapped, sideEffects, _) = try await subject.map(graph: graph, environment: environment)

            #expect(sideEffects.count == 4)
            let projectScheme = try #require(mapped.projects[projectPath]?.schemes.first)
            let workspaceScheme = try #require(mapped.workspace.schemes.first)
            for scheme in [projectScheme, workspaceScheme] {
                let runAction = try #require(scheme.runAction)
                let testAction = try #require(scheme.testAction)
                #expect(runAction.preActions.map(\.title) == ["Update Tuist cache debugger settings", "Existing run action"])
                #expect(testAction.preActions.map(\.title) == ["Update Tuist cache debugger settings", "Existing test action"])
                #expect(runAction.preActions.first?.target?.name == "App")
                #expect(testAction.preActions.first?.target?.name == "AppTests")
                #expect(runAction.postActions == graph.projects[projectPath]?.schemes.first?.runAction?.postActions)
                #expect(testAction.postActions == graph.projects[projectPath]?.schemes.first?.testAction?.postActions)
                for path in [runAction.customLLDBInitFile, testAction.customLLDBInitFile] {
                    let file = try #require(fileDescriptor(at: path, in: sideEffects))
                    let contents = try #require(file.contents.flatMap { String(data: $0, encoding: .utf8) })
                    #expect(contents.contains("command source"))
                    #expect(!contents.contains("symbols.use-swift-explicit-module-loader"))
                    #expect(!contents.contains("target.swift-framework-search-paths"))
                    #expect(!contents.contains("target.swift-module-search-paths"))
                }
            }
        }
    }

    @Test(.inTemporaryDirectory)
    func map_preservesOtherWorkspaceInitializersWhenRegeneratingSharedProjects() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let executor = SideEffectDescriptorExecutor()
        let fileSystem = FileSystem()
        var graph = compilationCacheGraph(at: projectPath)
        graph.workspace.name = "Standalone"
        let (standalone, standaloneFiles, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        try await executor.execute(sideEffects: standaloneFiles)
        let standaloneInit = try #require(standalone.workspace.schemes.first?.testAction?.customLLDBInitFile)
        let initialContents = try await fileSystem.readTextFile(at: standaloneInit)

        graph.workspace.name = "Root"
        let (_, cleanup) = try await DeleteDerivedDirectoryProjectMapper().map(project: #require(graph.projects[projectPath]))
        let (root, rootFiles, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        try await executor.execute(sideEffects: cleanup + rootFiles)
        let rootInit = try #require(root.workspace.schemes.first?.testAction?.customLLDBInitFile)

        #expect(standaloneInit != rootInit)
        #expect(try await fileSystem.readTextFile(at: standaloneInit) == initialContents)
        #expect(try await fileSystem.exists(rootInit))
    }

    @Test(.inTemporaryDirectory)
    func map_doesNotConfigureCompilationCachingWhenDebuggerAttachmentIsDisabled() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, attachDebugger: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        let (mapped, sideEffects, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(mapped == graph)
        #expect(sideEffects.isEmpty)
    }

    @Test(.inTemporaryDirectory)
    func map_configuresImplicitRunActionsWithoutChangingLaunchDefaults() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        for product: Product in [.app, .commandLineTool] {
            let primary = Target.test(name: "Primary", product: product)
            let secondary = Target.test(name: "Secondary", product: .app)
            let primaryReference = TargetReference(projectPath: projectPath, name: primary.name)
            let scheme = Scheme(
                name: "CheckBuild",
                buildAction: BuildAction(targets: [
                    primaryReference,
                    TargetReference(projectPath: projectPath, name: secondary.name),
                ])
            )
            let project = Project.test(
                path: projectPath,
                sourceRootPath: projectPath,
                settings: .test(configurations: [.debug("Development"): nil, .release("Production"): nil]),
                targets: [primary, secondary],
                schemes: [scheme]
            )
            let graph = Graph.test(
                workspace: .test(path: projectPath, projects: [projectPath], schemes: [scheme]),
                projects: [projectPath: project],
                dependencies: [
                    .target(name: primary.name, path: projectPath): [],
                    .target(name: secondary.name, path: projectPath): [],
                ]
            )

            let (mapped, sideEffects, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

            #expect(sideEffects.count == 2)
            let projectScheme = try #require(mapped.projects[projectPath]?.schemes.first)
            let workspaceScheme = try #require(mapped.workspace.schemes.first)
            for mappedScheme in [projectScheme, workspaceScheme] {
                let runAction = try #require(mappedScheme.runAction)
                #expect(runAction.configurationName == "Development")
                #expect(runAction.attachDebugger)
                #expect(runAction.customLLDBInitFile != nil)
                #expect(runAction.preActions.first?.target == primaryReference)
                #expect(runAction.executable == nil)
                #expect(runAction.filePath == nil)
                #expect(runAction.arguments == nil)
                #expect(runAction.options == RunActionOptions())
                #expect(runAction.diagnosticsOptions == SchemeDiagnosticsOptions(
                    mainThreadCheckerEnabled: true,
                    performanceAntipatternCheckerEnabled: true
                ))
                #expect(runAction.metalOptions == nil)
                #expect(runAction.postActions.isEmpty)
                #expect(!runAction.askForAppToLaunch)
                #expect(runAction.launchStyle == .automatically)
                #expect(runAction.customWorkingDirectory == nil)
                #expect(!runAction.useCustomWorkingDirectory)
                #expect(mappedScheme.buildAction == scheme.buildAction)
            }
        }
    }

    @Test(.inTemporaryDirectory)
    func map_keepsImplicitNonRunnableAndExtensionActionsUnchanged() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)

        for product: Product in [.framework, .appExtension, .messagesExtension, .extensionKitExtension] {
            let target = Target.test(name: "Target", product: product)
            let scheme = Scheme(
                name: target.name,
                buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: target.name)])
            )
            let project = Project.test(path: projectPath, sourceRootPath: projectPath, targets: [target], schemes: [scheme])
            let graph = Graph.test(
                workspace: .test(path: projectPath, projects: [projectPath], schemes: [scheme]),
                projects: [projectPath: project],
                dependencies: [.target(name: target.name, path: projectPath): []]
            )

            let (mapped, sideEffects, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

            #expect(mapped == graph)
            #expect(sideEffects.isEmpty)
        }
    }

    @Test(.inTemporaryDirectory)
    func map_doesNotChainGeneratedInitializersWhenAppliedAgain() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, environment) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let (remapped, sideEffects, _) = try await subject.map(graph: mapped, environment: environment)

        #expect(remapped == mapped)
        #expect(sideEffects.isEmpty)
    }

    @Test(.inTemporaryDirectory, arguments: [false, true], ["none", "generic", "xcode", "both", "broken", "results"])
    func generatedScript_sourcesUserInitializerOnlyWithoutCustomInit(
        customLLDBInitFiles: Bool,
        homeFiles: String
    ) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let home = projectPath.appending(component: #"home "quoted" café"#)
        let xcodeInitExists = ["xcode", "both", "broken", "results"].contains(homeFiles)
        if homeFiles != "none" {
            try await FileSystem().makeDirectory(at: home)
        }
        if xcodeInitExists {
            let diagnosticCommand: String
            switch homeFiles {
            case "broken": diagnosticCommand = "tuist-command-that-does-not-exist\n"
            case "results": diagnosticCommand = "settings show target.max-children-count\n"
            default: diagnosticCommand = ""
            }
            try await FileSystem().writeText(
                "settings set target.max-children-count 77\n" + diagnosticCommand
                    + "settings set target.source-map /user \"\(projectPath.pathString)\"\n",
                at: home.appending(component: ".lldbinit-Xcode")
            )
        }
        if ["generic", "both"].contains(homeFiles) {
            try await FileSystem().writeText(
                "settings set target.max-children-count 88\nsettings set target.source-map /generic \"\(projectPath.pathString)\"\n",
                at: home.appending(component: ".lldbinit")
            )
        }
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: customLLDBInitFiles)
        let (mapped, sideEffects, _) = try await CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
            .map(graph: graph, environment: MapperEnvironment())
        let scheme = try #require(mapped.projects[projectPath]?.schemes.first)
        let actions = [
            (script: scheme.runAction?.preActions.first?.scriptText, initPath: scheme.runAction?.customLLDBInitFile),
            (script: scheme.testAction?.preActions.first?.scriptText, initPath: scheme.testAction?.customLLDBInitFile),
        ]
        try writeCompilationPrefixMap(["/^root": projectPath.pathString], at: projectPath)

        for (index, action) in actions.enumerated() {
            let initial = try #require(fileDescriptor(at: action.initPath, in: sideEffects))
            let initialData = try #require(initial.contents)
            #expect(String(decoding: initialData, as: UTF8.self).contains("~/.lldbinit-Xcode") == !customLLDBInitFiles)
            let initPath = try #require(action.initPath)
            if !customLLDBInitFiles {
                try await FileSystem().makeDirectory(at: initPath.parentDirectory)
                try await FileSystem().writeText(String(decoding: initialData, as: UTF8.self), at: initPath)
                let output = try runProcess("/usr/bin/xcrun", arguments: [
                    "lldb", "--no-lldbinit", "--batch", "--source", initPath.pathString,
                    "-o", "settings show target.source-map",
                ], environment: ["PATH": "/usr/bin:/bin", "HOME": home.pathString], includeStandardError: true)
                #expect(output.contains("\"/user\" -> \"\(projectPath.pathString)\"") == xcodeInitExists)
                #expect(output.contains("\"/generic\" -> \"\(projectPath.pathString)\"") == (homeFiles == "generic"))
                #expect(output.contains("error: 'tuist-command-that-does-not-exist'") == (homeFiles == "broken"))
                #expect(!output.contains("(lldb) settings set target.source-map /user"))
                #expect(output.contains("target.max-children-count (unsigned) = ") == (homeFiles == "results"))
            }
            let scriptPath = projectPath.appending(component: "debugger-\(index).sh")
            try await FileSystem().writeText(#require(action.script), at: scriptPath)
            _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: [
                "PATH": "/usr/bin:/bin",
                "HOME": home.pathString,
                "COMPILATION_CACHE_ENABLE_CACHING": "YES",
                "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
                "TARGET_TEMP_DIR": projectPath.pathString,
            ])
            let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
            #expect(contents.contains(".lldbinit-Xcode") == (!customLLDBInitFiles && xcodeInitExists))
            #expect(contents.contains("custom ") == customLLDBInitFiles)
            #expect(contents.contains("settings set target.source-map"))
            if !customLLDBInitFiles, homeFiles != "none" {
                #expect(contents.hasPrefix("script import os; p = "))
                #expect(contents.contains(#"home \"quoted\" café/.lldbinit"#))
            }
            if !customLLDBInitFiles {
                let output = try runProcess("/usr/bin/xcrun", arguments: [
                    "lldb", "--no-lldbinit", "--batch", "--source", initPath.pathString,
                    "-o", "settings show target.source-map",
                    "-o", "settings show target.max-children-count",
                ], environment: ["PATH": "/usr/bin:/bin", "HOME": home.pathString], includeStandardError: true)
                #expect(!output.contains("\"/user\" -> "))
                #expect(!output.contains("\"/generic\" -> "))
                #expect(output.contains("\"/^root\" -> \"\(projectPath.pathString)\""))
                #expect(output.contains("target.max-children-count (unsigned) = 77") == xcodeInitExists)
                #expect(output.contains("target.max-children-count (unsigned) = 88") == (homeFiles == "generic"))
                #expect(output.contains("error: 'tuist-command-that-does-not-exist'") == (homeFiles == "broken"))
                #expect(!output.contains("(lldb) settings set target.source-map /user"))
                let resultLines = output.split(separator: "\n").filter { $0.hasPrefix("target.max-children-count (unsigned) = ") }
                #expect(resultLines.count == (homeFiles == "results" ? 2 : 1))
            }
        }
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_readsEvaluatedMappingsWithoutChangingTheModuleLoader() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let script = try #require(runAction.preActions.first?.scriptText)
        let initPath = try #require(runAction.customLLDBInitFile)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(script, at: scriptPath)

        let root = projectPath.pathString + #"/repo 'single' "double" \backslash $(touch ignored)"#
        let scratch = root + "/Tuist/.build"
        let custom = projectPath.pathString + "/Custom mapping with spaces"
        let sdk = try runProcess(
            "/usr/bin/xcrun",
            arguments: ["--sdk", "macosx", "--show-sdk-path"],
            environment: ["PATH": "/usr/bin:/bin"]
        )
        .trimmingCharacters(in: .whitespacesAndNewlines)
        let toolchain = projectPath.pathString + "/Swift.xctoolchain"
        let developer = try runProcess("/usr/bin/xcode-select", arguments: ["-p"], environment: ["PATH": "/usr/bin:/bin"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var prefixMappings = [
            "/^root": root,
            "/^spm": scratch,
            "/^custom": custom,
            "/^sdk": sdk,
            "/^xcode": developer,
        ]
        try writeCompilationPrefixMap(prefixMappings, at: projectPath)
        var environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            "CLANG_ENABLE_PREFIX_MAPPING": "YES",
            "SWIFT_ENABLE_PROJECT_PREFIX_MAPPING": "NO",
            "CLANG_ENABLE_PROJECT_PREFIX_MAPPING": "NO",
            "SWIFT_OTHER_PREFIX_MAPPINGS": [shellQuoted(root + "=/^root"), shellQuoted(scratch + "=/^spm")]
                .joined(separator: " "),
            "CLANG_OTHER_PREFIX_MAPPINGS": [shellQuoted(root + "=/^root"), shellQuoted(custom + "=/^custom")]
                .joined(separator: " "),
            "SDKROOT": sdk,
            "DT_TOOLCHAIN_DIR": toolchain,
            "TOOLCHAIN_DIR": "/Metal.xctoolchain",
            "DEVELOPER_DIR": developer,
            "PROJECT_DIR": projectPath.pathString,
            "PROJECT_TEMP_DIR": projectPath.appending(component: "intermediates").pathString,
            "BUILT_PRODUCTS_DIR": projectPath.appending(component: "products").pathString,
            "COMPILATION_CACHE_CAS_PATH": projectPath.appending(component: "Compilation cache").pathString,
        ]

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        let sourceMap = try #require(contents.split(separator: "\n").first { $0.hasPrefix("settings set target.source-map ") })
        let parsed = try runProcess(
            "/usr/bin/python3",
            arguments: ["-c", "import json, shlex, sys; print(json.dumps(shlex.split(sys.argv[1])))", String(sourceMap)],
            environment: environment
        )
        let arguments = try JSONDecoder().decode([String].self, from: Data(parsed.utf8))
        #expect(Array(arguments.prefix(3)) == ["settings", "set", "target.source-map"])
        let pairs = stride(from: 3, to: arguments.count - 1, by: 2).map { (arguments[$0], arguments[$0 + 1]) }
        #expect(Dictionary(pairs, uniquingKeysWith: { first, _ in first }) == [
            "/^xcode": developer, "/^toolchain": toolchain, "/^spm": scratch,
            "/^sdk": sdk, "/^root": root, "/^custom": custom,
        ])
        let projectAliases: Set = ["/^spm", "/^root", "/^custom", "/^toolchain"]
        #expect(pairs.map(\.0).filter(projectAliases.contains) == ["/^spm", "/^root", "/^custom", "/^toolchain"])
        #expect(contents.hasPrefix("settings set target.source-map "))
        #expect(contents.contains("\ncommand source -s 0 "))
        #expect(contents.contains("\nsettings set symbols.cas-path \"\(projectPath.pathString)/Compilation cache/builtin\"\n"))
        #expect(contents.contains("\nsettings set symbols.cas-plugin-path \"\"\n"))
        #expect(!contents.contains("symbols.use-swift-explicit-module-loader"))
        #expect(!contents.contains("target.swift-framework-search-paths"))
        #expect(!contents.contains("target.swift-module-search-paths"))
        #expect(!contents.contains("target.swift-extra-clang-flags"))
        #expect(!FileManager.default.fileExists(atPath: projectPath.appending(component: "ignored").pathString))

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        #expect(try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8) == contents)

        environment["SWIFT_ENABLE_PROJECT_PREFIX_MAPPING"] = "YES"
        prefixMappings["/^src"] = projectPath.pathString
        prefixMappings["/^derived"] = projectPath.appending(component: "intermediates").pathString
        prefixMappings["/^built"] = projectPath.appending(component: "products").pathString
        try writeCompilationPrefixMap(prefixMappings, at: projectPath)
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        let withProjectMappings = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withProjectMappings.contains("\"/^src\" \"\(projectPath.pathString)\""))
        #expect(withProjectMappings.contains("\"/^derived\" \"\(projectPath.pathString)/intermediates\""))
        #expect(withProjectMappings.contains("\"/^built\" \"\(projectPath.pathString)/products\""))

        environment.removeValue(forKey: "SWIFT_ENABLE_PREFIX_MAPPING")
        environment.removeValue(forKey: "CLANG_ENABLE_PREFIX_MAPPING")
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        let withoutPrefixMapping = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withoutPrefixMapping.hasPrefix("command source -s 0 "))
        #expect(!withoutPrefixMapping.contains("target.source-map"))
        #expect(withoutPrefixMapping
            .contains("\nsettings set symbols.cas-path \"\(projectPath.pathString)/Compilation cache/builtin\"\n"))
        #expect(withoutPrefixMapping.contains("\nsettings set symbols.cas-plugin-path \"\"\n"))

        environment["COMPILATION_CACHE_ENABLE_PLUGIN"] = "YES"
        environment["COMPILATION_CACHE_PLUGIN_PATH"] = projectPath.appending(component: "libtuist_cas_plugin.dylib").pathString
        environment["COMPILATION_CACHE_REMOTE_SERVICE_PATH"] = projectPath.appending(component: "cas-proxy.sock").pathString
        environment["OTHER_SWIFT_FLAGS"] = "$(inherited) -cas-plugin-option tuist-instance=test/project"
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        let withoutPrefixMappingWithPlugin = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(!withoutPrefixMappingWithPlugin.contains("target.source-map"))
        #expect(withoutPrefixMappingWithPlugin
            .contains("\nsettings set symbols.cas-path \"\(projectPath.pathString)/Compilation cache/plugin\"\n"))
        #expect(withoutPrefixMappingWithPlugin
            .contains("\nsettings set symbols.cas-plugin-path \"\(projectPath.pathString)/libtuist_cas_plugin.dylib\"\n"))
        #expect(withoutPrefixMappingWithPlugin
            .contains(
                "\nsettings set symbols.cas-plugin-options \"remote-service-path=\(projectPath.pathString)/cas-proxy.sock\" \"tuist-instance=test/project\"\n"
            ))

        environment["COMPILATION_CACHE_ENABLE_CACHING"] = "NO"
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, workingDirectory: projectPath)
        let withoutCaching = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withoutCaching.hasPrefix("command source -s 0 "))
        #expect(!withoutCaching.contains("target.source-map"))
    }

    @Test(.inTemporaryDirectory, arguments: [#"repo "quoted""#, #"repo "unmatched"#, #"repo \backslash=directory"#])
    func generatedScript_preservesLiteralCharactersInXcodeExpandedMappings(directoryName: String) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let scheme = try #require(mapped.projects[projectPath]?.schemes.first)
        let root = projectPath.appending(component: directoryName).pathString
        let mappings = ["/^root": root]
        try writeCompilationPrefixMap(mappings, at: projectPath)
        let environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            // Xcode retains the surrounding expression quotes without escaping expanded path characters.
            "SWIFT_OTHER_PREFIX_MAPPINGS": "\"\(root)=/^root\"",
            "TARGET_TEMP_DIR": projectPath.pathString,
        ]
        let actions = [
            (script: scheme.runAction?.preActions.first?.scriptText, initPath: scheme.runAction?.customLLDBInitFile),
            (script: scheme.testAction?.preActions.first?.scriptText, initPath: scheme.testAction?.customLLDBInitFile),
        ]

        for (index, action) in actions.enumerated() {
            let scriptPath = projectPath.appending(component: "debugger-\(index).sh")
            try await FileSystem().writeText(#require(action.script), at: scriptPath)
            _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)
            let initPath = try #require(action.initPath)
            let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
            let sourceMap = try #require(contents.split(separator: "\n").first)
            let parsed = try runProcess(
                "/usr/bin/python3",
                arguments: ["-c", "import json, shlex, sys; print(json.dumps(shlex.split(sys.argv[1])))", String(sourceMap)],
                environment: environment
            )
            let arguments = try JSONDecoder().decode([String].self, from: Data(parsed.utf8))
            #expect(arguments == ["settings", "set", "target.source-map", "/^root", root])
        }
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_createsInitializerWithoutCustomInitOrCachedModules() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let scheme = try #require(mapped.projects[projectPath]?.schemes.first)
        let actions = [
            (script: scheme.runAction?.preActions.first?.scriptText, initPath: scheme.runAction?.customLLDBInitFile),
            (script: scheme.testAction?.preActions.first?.scriptText, initPath: scheme.testAction?.customLLDBInitFile),
        ]
        try writeCompilationPrefixMap(["/^root": projectPath.pathString], at: projectPath)
        var environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
            "COMPILATION_CACHE_CAS_PATH": projectPath.appending(component: "cas").pathString,
        ]

        for (index, action) in actions.enumerated() {
            let script = try #require(action.script)
            let initPath = try #require(action.initPath)
            let scriptPath = projectPath.appending(component: "debugger-\(index).sh")
            try await FileSystem().writeText(script, at: scriptPath)
            environment["COMPILATION_CACHE_ENABLE_CACHING"] = "YES"
            _ = try runProcess(
                "/bin/sh",
                arguments: [scriptPath.pathString],
                environment: environment,
                workingDirectory: projectPath
            )
            let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
            #expect(contents.split(separator: "\n").map(String.init) == [
                "settings set target.source-map \"/^root\" \"\(projectPath.pathString)\"",
                "settings set symbols.cas-path \"\(projectPath.pathString)/cas/builtin\"",
                "settings set symbols.cas-plugin-path \"\"",
            ])

            environment["COMPILATION_CACHE_ENABLE_CACHING"] = "NO"
            _ = try runProcess(
                "/bin/sh",
                arguments: [scriptPath.pathString],
                environment: environment,
                workingDirectory: projectPath
            )
            #expect(try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8).isEmpty)
        }
    }

    @Test(.inTemporaryDirectory, arguments: [
        (["CI": "true"], false),
        (["CI": "1"], false),
        (["JENKINS_URL": "https://jenkins.example.com"], false),
        (["CI": "false"], true),
        ([:], true),
    ])
    func generatedScript_doesNothingOnCI(ciEnvironment: [String: String], writesInitializer: Bool) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let action = try #require(mapped.projects[projectPath]?.schemes.first?.testAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(try #require(action.preActions.first?.scriptText), at: scriptPath)
        try writeCompilationPrefixMap(["/^root": projectPath.pathString], at: projectPath)
        let environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
        ].merging(ciEnvironment) { $1 }

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)

        #expect(try await FileSystem().exists(try #require(action.customLLDBInitFile)) == writesInitializer)
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_ordersSourceMapTheWayTheCompilersResolvePrefixes() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(#require(runAction.preActions.first?.scriptText), at: scriptPath)
        let root = projectPath.pathString
        let products = root + "/DerivedData/Build/Products"
        let intermediates = root + "/DerivedData/Build/Intermediates.noindex"
        try writeCompilationPrefixMap([
            "/^src": root,
            "/^workspace": root,
            "/^root": root,
            "/^spm": root + "/Tuist/.build",
            "/^products": products,
            "/^built": products + "/Debug-iphonesimulator",
            "/^intermediates": intermediates,
            "/^derived": intermediates + "/App.build",
        ], at: projectPath)
        let environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
        ]

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)

        let initPath = try #require(runAction.customLLDBInitFile)
        let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        let sourceMap = try #require(contents.split(separator: "\n").first)
        let parsed = try runProcess(
            "/usr/bin/python3",
            arguments: ["-c", "import json, shlex, sys; print(json.dumps(shlex.split(sys.argv[1])))", String(sourceMap)],
            environment: environment
        )
        let arguments = try JSONDecoder().decode([String].self, from: Data(parsed.utf8))
        #expect(Array(arguments.prefix(3)) == ["settings", "set", "target.source-map"])
        #expect(stride(from: 3, to: arguments.count, by: 2).map { arguments[$0] } == [
            "/^derived", "/^built", "/^intermediates", "/^products", "/^spm", "/^root", "/^workspace", "/^src",
        ])
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_runsWhenXcodeExportsTheAutomaticSDKOfMultiplatformTargets() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(#require(runAction.preActions.first?.scriptText), at: scriptPath)
        try writeCompilationPrefixMap(["/^root": projectPath.pathString], at: projectPath)

        // `/usr/bin/python3` and `/usr/bin/xcrun` resolve tools for `SDKROOT`, and `auto` is not an SDK they can locate.
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: [
            "PATH": "/usr/bin:/bin",
            "SDKROOT": "auto",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
        ])

        let initPath = try #require(runAction.customLLDBInitFile)
        let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(contents.hasPrefix("settings set target.source-map \"/^root\" \"\(projectPath.pathString)\"\n"))
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_pointsLLDBAtTheCompilationCache() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: false)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(#require(runAction.preActions.first?.scriptText), at: scriptPath)
        let initPath = try #require(runAction.customLLDBInitFile)
        let derivedData = projectPath.appending(component: "DerivedData")
        let projectDerivedData = derivedData.appending(component: "App-abc")
        // The script runs `/usr/bin/python3`, an `xcrun` shim that fails when `DEVELOPER_DIR` does not exist.
        let developer = try runProcess("/usr/bin/xcode-select", arguments: ["-p"], environment: ["PATH": "/usr/bin:/bin"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "COMPILATION_CACHE_ENABLE_PLUGIN": "YES",
            "COMPILATION_CACHE_CAS_PATH": projectPath.appending(component: "Shared cache").pathString,
            "COMPILATION_CACHE_REMOTE_SERVICE_PATH": "/tmp/cas.sock",
            "OTHER_SWIFT_FLAGS": "-cas-plugin-option upload=NO",
            "DERIVED_DATA_DIR": derivedData.pathString,
            "BUILD_DIR": projectDerivedData.appending(components: "Build", "Products").pathString,
            "DEVELOPER_DIR": developer,
        ]

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)
        let withCASPath = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withCASPath.split(separator: "\n").map(String.init) == [
            "settings set symbols.cas-path \"\(projectPath.pathString)/Shared cache/plugin\"",
            "settings set symbols.cas-plugin-path \"\(developer)/usr/lib/libToolchainCASPlugin.dylib\"",
            "settings set symbols.cas-plugin-options \"remote-service-path=/tmp/cas.sock\" \"upload=NO\"",
        ])

        environment["COMPILATION_CACHE_CAS_PATH"] = nil
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)
        let withDerivedDataDirectory = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withDerivedDataDirectory.hasPrefix(
            "settings set symbols.cas-path \"\(derivedData.pathString)/CompilationCache.noindex/plugin\"\n"
        ))

        environment["DERIVED_DATA_DIR"] = nil
        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)
        let withBuildDirectory = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(withBuildDirectory.hasPrefix(
            "settings set symbols.cas-path \"\(projectDerivedData.pathString)/CompilationCache.noindex/plugin\"\n"
        ))
    }

    @Test(.inTemporaryDirectory, arguments: [false, true])
    func generatedScript_preservesCustomInitializerWhenPrefixMapIsUnavailable(hasTargetTempDirectory: Bool) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(#require(runAction.preActions.first?.scriptText), at: scriptPath)
        var environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
        ]
        if hasTargetTempDirectory {
            environment["TARGET_TEMP_DIR"] = projectPath.pathString
        }

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment)

        let initPath = try #require(runAction.customLLDBInitFile)
        let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(contents.hasPrefix("command source -s 0 "))
        #expect(!contents.contains("target.source-map"))
    }

    @Test(.inTemporaryDirectory)
    func generatedScript_preservesCustomInitializerWhenPrefixMapCannotBeRead() async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let subject = CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
        let (mapped, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())
        let runAction = try #require(mapped.projects[projectPath]?.schemes.first?.runAction)
        let scriptPath = projectPath.appending(component: "debugger.sh")
        try await FileSystem().writeText(#require(runAction.preActions.first?.scriptText), at: scriptPath)
        try await FileSystem().writeText("{", at: projectPath.appending(component: "compilation-prefix-map.json"))
        let environment = [
            "PATH": "/usr/bin:/bin",
            "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
            "TARGET_TEMP_DIR": projectPath.pathString,
        ]

        _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: environment, expectedStatus: 1)

        let initPath = try #require(runAction.customLLDBInitFile)
        let contents = try String(contentsOf: URL(fileURLWithPath: initPath.pathString), encoding: .utf8)
        #expect(contents.hasPrefix("command source -s 0 "))
        #expect(!contents.contains("target.source-map"))
    }

    @Test(.inTemporaryDirectory, arguments: ["set", "append"])
    func generatedScript_preservesExplicitInitializerSourceMapOverrides(command: String) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let graph = compilationCacheGraph(at: projectPath)
        let originalScheme = try #require(graph.projects[projectPath]?.schemes.first)
        let (mapped, _, _) = try await CachedModulesDebuggingGraphMapper(compilationCachingEnabled: true)
            .map(graph: graph, environment: MapperEnvironment())
        let scheme = try #require(mapped.projects[projectPath]?.schemes.first)
        try writeCompilationPrefixMap(["/^root": projectPath.pathString], at: projectPath)
        let actions = [
            (
                originalScheme.runAction?.customLLDBInitFile,
                scheme.runAction?.customLLDBInitFile,
                scheme.runAction?.preActions.first
            ),
            (
                originalScheme.testAction?.customLLDBInitFile,
                scheme.testAction?.customLLDBInitFile,
                scheme.testAction?.preActions.first
            ),
        ]
        for (originalPath, generatedPath, preAction) in actions {
            try await FileSystem().writeText(
                "settings \(command) target.source-map /custom \"\(projectPath.pathString)\"\n",
                at: #require(originalPath)
            )
            let scriptPath = projectPath.appending(component: "debugger.sh")
            try await FileSystem().writeText(#require(preAction?.scriptText), at: scriptPath)
            _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: [
                "PATH": "/usr/bin:/bin",
                "COMPILATION_CACHE_ENABLE_CACHING": "YES",
                "SWIFT_ENABLE_PREFIX_MAPPING": "YES",
                "TARGET_TEMP_DIR": projectPath.pathString,
            ])
            let output = try runProcess("/usr/bin/xcrun", arguments: [
                "lldb", "--no-lldbinit", "--batch", "--source", #require(generatedPath).pathString,
                "-o", "settings show target.source-map",
            ], environment: ["PATH": "/usr/bin:/bin", "HOME": projectPath.pathString], includeStandardError: true)
            #expect(output.contains("\"/custom\" -> \"\(projectPath.pathString)\""))
            #expect(output.contains("\"/^root\" -> \"\(projectPath.pathString)\"") == (command == "append"))
        }
    }

    @Test(.inTemporaryDirectory, arguments: [true, false], [true, false])
    func cachedModules_preserveUserModuleLoaderPolicy(explicitLoader: Bool, customInitializer: Bool) async throws {
        let projectPath = try #require(FileSystem.temporaryTestDirectory)
        let sourceGraph = compilationCacheGraph(at: projectPath, customLLDBInitFiles: customInitializer)
        var cachedGraph = sourceGraph
        let artifact = GraphDependency.testXCFramework(
            path: projectPath.appending(component: "Feature.xcframework"), linking: .dynamic
        )
        cachedGraph.dependencies[.target(name: "App", path: projectPath)] = [artifact]
        cachedGraph.dependencies[.target(name: "AppTests", path: projectPath)] = [artifact]
        cachedGraph.dependencies[artifact] = []
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = sourceGraph
        let (mapped, sideEffects, _) = try await subject.map(graph: cachedGraph, environment: environment)
        let originalScheme = try #require(sourceGraph.projects[projectPath]?.schemes.first)
        let scheme = try #require(mapped.projects[projectPath]?.schemes.first)
        let actions = [
            (
                originalScheme.runAction?.customLLDBInitFile,
                scheme.runAction?.customLLDBInitFile,
                scheme.runAction?.preActions.first
            ),
            (
                originalScheme.testAction?.customLLDBInitFile,
                scheme.testAction?.customLLDBInitFile,
                scheme.testAction?.preActions.first
            ),
        ]
        let value = explicitLoader ? "true" : "false"
        for (originalPath, generatedPath, preAction) in actions {
            try await FileSystem().writeText(
                "settings set symbols.use-swift-explicit-module-loader \(value)\n",
                at: originalPath ?? projectPath.appending(component: ".lldbinit-Xcode")
            )
            let initPath = try #require(generatedPath)
            let descriptor = try #require(fileDescriptor(at: initPath, in: sideEffects))
            try await FileSystem().makeDirectory(at: initPath.parentDirectory)
            try await FileSystem().writeText(String(decoding: #require(descriptor.contents), as: UTF8.self), at: initPath)
            let processEnvironment = ["PATH": "/usr/bin:/bin", "HOME": projectPath.pathString]
            for refresh in [false, true] {
                if refresh {
                    let scriptPath = projectPath.appending(component: "debugger.sh")
                    try await FileSystem().writeText(#require(preAction?.scriptText), at: scriptPath)
                    _ = try runProcess("/bin/sh", arguments: [scriptPath.pathString], environment: processEnvironment)
                }
                let output = try runProcess("/usr/bin/xcrun", arguments: [
                    "lldb", "--no-lldbinit", "--batch", "--source", initPath.pathString,
                    "-o", "settings show symbols.use-swift-explicit-module-loader",
                ], environment: processEnvironment, includeStandardError: true)
                #expect(output.contains("symbols.use-swift-explicit-module-loader (boolean) = \(value)"))
            }
        }
    }

    @Test(.inTemporaryDirectory, arguments: ["missing-plan", "malformed-plan", "symbol-tool-failure"])
    func symbolPreparationFailurePreservesTheCompilerSourceMap(failure: String) async throws {
        let root = try #require(FileSystem.temporaryTestDirectory)
        let original = compilationCacheGraph(at: root)
        var cached = original
        let artifactPath = root.appending(component: "Feature.xcframework")
        let artifact = GraphDependency.testXCFramework(path: artifactPath, linking: .static)
        cached.dependencies[.target(name: "App", path: root)] = [artifact]
        cached.dependencies[artifact] = []
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = original
        environment.cachedModuleSourceMappings[artifactPath] = [DebuggerSourceMapping(
            original: try AbsolutePath(validating: "/producer/Feature.swift"), current: root.appending(component: "Feature.swift")
        )]
        let (mapped, sideEffects, _) = try await subject.map(graph: cached, environment: environment)
        let action = try #require(mapped.projects[root]?.schemes.first?.runAction)
        for effect in sideEffects {
            guard case let .file(file) = effect, let contents = file.contents else { continue }
            try await FileSystem().makeDirectory(at: file.path.parentDirectory)
            try contents.write(to: file.path.url)
        }
        let plan = try #require(sideEffects.compactMap { effect -> FileDescriptor? in
            guard case let .file(file) = effect, file.path.basename.hasSuffix("-run-sources.json") else { return nil }
            return file
        }.first)
        if failure == "missing-plan" { try await FileSystem().remove(plan.path) }
        if failure == "malformed-plan" { try await FileSystem().writeText("{broken", at: plan.path) }
        let temporary = root.appending(component: "compiler")
        let products = root.appending(component: "products")
        let binary = products.appending(components: "App.app", "Contents", "MacOS", "App")
        try await FileSystem().makeDirectory(at: temporary)
        try await FileSystem().makeDirectory(at: binary.parentDirectory)
        try await FileSystem().writeText("not a Mach-O image", at: binary)
        try writeCompilationPrefixMap(["/^root": root.pathString], at: temporary)
        let script = root.appending(component: "prepare.sh")
        try await FileSystem().writeText(#require(action.preActions.first?.scriptText), at: script)
        let output = try runProcess("/bin/sh", arguments: [script.pathString], environment: [
            "PATH": "/usr/bin:/bin", "HOME": root.pathString, "COMPILATION_CACHE_ENABLE_CACHING": "YES",
            "SWIFT_ENABLE_PREFIX_MAPPING": "YES", "TARGET_TEMP_DIR": temporary.pathString,
            "TARGET_BUILD_DIR": products.pathString, "EXECUTABLE_PATH": "App.app/Contents/MacOS/App",
            "FULL_PRODUCT_NAME": "App.app",
        ], includeStandardError: true, expectedStatus: 1)
        #expect(output.contains("cached debug symbols could not be prepared"))
        let contents = try String(contentsOf: #require(action.customLLDBInitFile).url, encoding: .utf8)
        #expect(contents.contains("settings set target.source-map \"/^root\" \"\(root.pathString)\""))
        #expect(contents.contains("command source -s 0"))
    }

    @Test(.inTemporaryDirectory, arguments: [true, false])
    func debugPrefixMappedSourcesResolveThroughTheSourceMapWithoutSymbolPreparation(sameLayout: Bool) async throws {
        let temporary = try #require(FileSystem.temporaryTestDirectory)
        let root = temporary.appending(component: "checkout")
        let link = temporary.appending(component: "link")
        try await FileSystem().makeDirectory(at: root.appending(component: "App"))
        try await FileSystem().createSymbolicLink(from: link, to: root)
        let original = compilationCacheGraph(at: root, customLLDBInitFiles: false)
        var cached = original
        let artifactPath = root.appending(component: "Feature.xcframework")
        let artifact = GraphDependency.testXCFramework(path: artifactPath, linking: .static)
        cached.dependencies[.target(name: "App", path: root)] = [artifact]
        cached.dependencies[artifact] = []
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = original
        environment.cachedModuleSourceMappings[artifactPath] = [
            DebuggerSourceMapping(
                original: try AbsolutePath(validating: "/^root/Modules/Feature.swift"),
                current: root.appending(components: "Modules", "Feature.swift")
            ),
            DebuggerSourceMapping(
                original: try AbsolutePath(validating: "/^root/Modules/Other.swift"),
                current: root.appending(components: sameLayout ? ["Modules"] : ["Moved", "Modules"])
                    .appending(component: "Other.swift")
            ),
        ]
        let (mapped, sideEffects, _) = try await subject.map(graph: cached, environment: environment)
        let action = try #require(mapped.projects[root]?.schemes.first?.runAction)
        for effect in sideEffects {
            guard case let .file(file) = effect, let contents = file.contents else { continue }
            try await FileSystem().makeDirectory(at: file.path.parentDirectory)
            try contents.write(to: file.path.url)
        }
        let products = temporary.appending(component: "products")
        let binary = products.appending(components: "App.app", "Contents", "MacOS", "App")
        try await FileSystem().makeDirectory(at: binary.parentDirectory)
        try await FileSystem().writeText("not a Mach-O image", at: binary)
        let script = temporary.appending(component: "prepare.sh")
        try await FileSystem().writeText(#require(action.preActions.first?.scriptText), at: script)

        let output = try runProcess("/bin/sh", arguments: [script.pathString], environment: [
            "PATH": "/usr/bin:/bin", "HOME": temporary.pathString, "TARGET_BUILD_DIR": products.pathString,
            "EXECUTABLE_PATH": "App.app/Contents/MacOS/App", "FULL_PRODUCT_NAME": "App.app",
            "PROJECT_DIR": link.appending(component: "App").pathString,
        ], includeStandardError: true, expectedStatus: sameLayout ? 0 : 1)

        let contents = try String(contentsOf: #require(action.customLLDBInitFile).url, encoding: .utf8)
        if sameLayout {
            let sourceMap = try #require(contents.split(separator: "\n").first)
            let parsed = try runProcess(
                "/usr/bin/python3",
                arguments: ["-c", "import json, shlex, sys; print(json.dumps(shlex.split(sys.argv[1])))", String(sourceMap)],
                environment: ["PATH": "/usr/bin:/bin"]
            )
            let arguments = try JSONDecoder().decode([String].self, from: Data(parsed.utf8))
            // Xcode's spelling of the root first, then the generated one: LLDB matches breakpoints by spelling.
            #expect(Array(arguments.prefix(7)) == [
                "settings", "set", "target.source-map", "/^root", link.pathString, "/^root", root.pathString,
            ])
            #expect(try await !FileSystem().exists(products.appending(component: "App.app.dSYM")))
        } else {
            // Sources that moved within the checkout keep relying on symbol preparation.
            #expect(!contents.contains("target.source-map"))
            #expect(output.contains("debug companion could not be prepared"))
        }
    }

    @Test(.inTemporaryDirectory)
    func debugPrefixMapRootSurvivesAnExplicitInitializerThatReplacesTheSourceMap() async throws {
        let root = try #require(FileSystem.temporaryTestDirectory)
        let original = compilationCacheGraph(at: root)
        var cached = original
        let artifactPath = root.appending(component: "Feature.xcframework")
        let artifact = GraphDependency.testXCFramework(path: artifactPath, linking: .static)
        cached.dependencies[.target(name: "App", path: root)] = [artifact]
        cached.dependencies[artifact] = []
        var environment = MapperEnvironment()
        environment.initialGraphWithSources = original
        environment.cachedModuleSourceMappings[artifactPath] = [DebuggerSourceMapping(
            original: try AbsolutePath(validating: "/^root/Feature.swift"), current: root.appending(component: "Feature.swift")
        )]
        let originalInitializer = try #require(original.projects[root]?.schemes.first?.runAction?.customLLDBInitFile)
        let (mapped, sideEffects, _) = try await subject.map(graph: cached, environment: environment)
        let action = try #require(mapped.projects[root]?.schemes.first?.runAction)
        for effect in sideEffects {
            guard case let .file(file) = effect, let contents = file.contents else { continue }
            try await FileSystem().makeDirectory(at: file.path.parentDirectory)
            try contents.write(to: file.path.url)
        }
        try await FileSystem().writeText(
            "settings set target.source-map /custom \"\(root.pathString)\"\n", at: originalInitializer
        )
        let script = root.appending(component: "prepare.sh")
        try await FileSystem().writeText(#require(action.preActions.first?.scriptText), at: script)
        _ = try runProcess("/bin/sh", arguments: [script.pathString], environment: ["PATH": "/usr/bin:/bin"])

        let output = try runProcess("/usr/bin/xcrun", arguments: [
            "lldb", "--no-lldbinit", "--batch", "--source", #require(action.customLLDBInitFile).pathString,
            "-o", "settings show target.source-map",
        ], environment: ["PATH": "/usr/bin:/bin", "HOME": root.pathString], includeStandardError: true)
        // The explicit initializer still decides first, but cached binaries keep resolving `/^root`.
        let custom = try #require(output.range(of: "\"/custom\" -> \"\(root.pathString)\""))
        let alias = try #require(output.range(of: "\"/^root\" -> \"\(root.pathString)\""))
        #expect(custom.lowerBound < alias.lowerBound)
    }

    private func compilationCacheGraph(
        at projectPath: AbsolutePath,
        attachDebugger: Bool = true,
        customLLDBInitFiles: Bool = true
    ) -> Graph {
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let scheme = Scheme.test(
            name: "App",
            buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            testAction: TestAction.test(
                targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
                attachDebugger: attachDebugger,
                preActions: [ExecutionAction(
                    title: "Existing test action",
                    scriptText: "echo test",
                    target: nil,
                    shellPath: nil
                )],
                postActions: [ExecutionAction(
                    title: "Existing test cleanup",
                    scriptText: "echo cleanup",
                    target: nil,
                    shellPath: nil
                )],
                customLLDBInitFile: customLLDBInitFiles ? projectPath.appending(component: "custom test.lldbinit") : nil
            ),
            runAction: RunAction.test(
                attachDebugger: attachDebugger,
                customLLDBInitFile: customLLDBInitFiles ? projectPath.appending(component: "custom run.lldbinit") : nil,
                preActions: [ExecutionAction(title: "Existing run action", scriptText: "echo run", target: nil, shellPath: nil)],
                postActions: [ExecutionAction(
                    title: "Existing run cleanup",
                    scriptText: "echo cleanup",
                    target: nil,
                    shellPath: nil
                )],
                executable: TargetReference(projectPath: projectPath, name: "App")
            )
        )
        let project = Project.test(path: projectPath, sourceRootPath: projectPath, targets: [app, tests], schemes: [scheme])
        return Graph.test(
            workspace: Workspace.test(path: projectPath, projects: [projectPath], schemes: [scheme]),
            projects: [projectPath: project],
            dependencies: [
                .target(name: "App", path: projectPath): [],
                .target(name: "AppTests", path: projectPath): [],
            ]
        )
    }

    private func writeCompilationPrefixMap(_ mappings: [String: String], at targetTempDirectory: AbsolutePath) throws {
        let path = targetTempDirectory.appending(component: "compilation-prefix-map.json")
        let data = try JSONEncoder().encode(mappings)
        try data.write(to: URL(fileURLWithPath: path.pathString))
    }

    private func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

    private func runProcess(
        _ executable: String,
        arguments: [String],
        environment: [String: String],
        includeStandardError: Bool = false,
        workingDirectory: AbsolutePath? = nil,
        expectedStatus: Int32 = 0
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = workingDirectory.map { URL(fileURLWithPath: $0.pathString) }
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        let errorText = String(decoding: errorData, as: UTF8.self)
        #expect(process.terminationStatus == expectedStatus, Comment(rawValue: text + errorText))
        return includeStandardError ? text + errorText : text
    }

    private func fileDescriptor(
        at path: AbsolutePath?,
        in sideEffects: [SideEffectDescriptor]
    ) -> FileDescriptor? {
        sideEffects.compactMap { sideEffect in
            guard case let .file(file) = sideEffect, file.path == path else { return nil }
            return file
        }.first
    }
}
