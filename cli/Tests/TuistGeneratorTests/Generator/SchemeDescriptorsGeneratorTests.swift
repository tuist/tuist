import Foundation
import Path
import Testing
import TuistCore
import TuistSupport
import XcodeGraph
import XcodeProj
import XCTest

import TestCoverageAttribution
@testable import TuistGenerator
@testable import TuistTesting

final class SchemeDescriptorsGeneratorTests: XCTestCase {
    var subject: SchemeDescriptorsGenerator!

    override func setUp() {
        super.setUp()
        subject = SchemeDescriptorsGenerator()
    }

    override func tearDown() {
        subject = nil
        super.tearDown()
    }

    // MARK: - Build Action Tests

    func test_schemeBuildAction_whenSingleProject() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let scheme = Scheme.test(buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]))

        let app = Target.test(name: "App", product: .app)
        let targets = [app]

        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: targets
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: [
                xcodeProjPath: generatedProject(targets: targets, projectPath: "\(xcodeProjPath)"),
            ]
        )

        // When
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildActionEntries.count, 1)
        let entry = try XCTUnwrap(result.buildActionEntries.first)
        let buildableReference = entry.buildableReference
        XCTAssertEqual(entry.buildFor, [.analyzing, .archiving, .profiling, .running, .testing])

        XCTAssertEqual(buildableReference.referencedContainer, "container:Projects/Project/Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "App.app")
        XCTAssertEqual(buildableReference.blueprintName, "App")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")

        XCTAssertEqual(result.parallelizeBuild, true)
        XCTAssertEqual(result.buildImplicitDependencies, true)
    }

    func test_schemeBuildAction_findImplicitDependenciesFalse() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let scheme = Scheme.test(
            buildAction: BuildAction(
                targets: [TargetReference(projectPath: projectPath, name: "App")],
                findImplicitDependencies: false
            )
        )

        let app = Target.test(name: "App", product: .app)
        let targets = [app]

        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: targets
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: [
                xcodeProjPath: generatedProject(targets: targets, projectPath: "\(xcodeProjPath)"),
            ]
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildImplicitDependencies, false)
    }

    func test_schemeBuildAction_whenSingleProjectAndXcodeProjPathDiffers() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let xcodeProjPath = try AbsolutePath(validating: "/differentpath/Workspace/project.xcodeproj")
        let scheme = Scheme.test(buildAction: BuildAction(targets: [TargetReference(projectPath: projectPath, name: "App")]))

        let app = Target.test(name: "App", product: .app)
        let targets = [app]

        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: targets
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/differentpath/Workspace"),
            generatedProjects: [
                xcodeProjPath: generatedProject(targets: targets, projectPath: xcodeProjPath.pathString),
            ]
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildActionEntries.count, 1)
        let entry = try XCTUnwrap(result.buildActionEntries.first)
        let buildableReference = entry.buildableReference
        XCTAssertEqual(entry.buildFor, [.analyzing, .archiving, .profiling, .running, .testing])

        XCTAssertEqual(buildableReference.referencedContainer, "container:project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "App.app")
        XCTAssertEqual(buildableReference.blueprintName, "App")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")

        XCTAssertEqual(result.parallelizeBuild, true)
        XCTAssertEqual(result.buildImplicitDependencies, true)
    }

    func test_schemeBuildAction_whenMultipleProject() throws {
        // Given
        let projectAPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/ProjectA")
        let xcodeProjAPath = projectAPath.appending(component: "project.xcodeproj")
        let projectBPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/ProjectB")
        let xcodeProjBPath = projectBPath.appending(component: "project.xcodeproj")

        let buildAction = BuildAction(targets: [
            TargetReference(projectPath: projectAPath, name: "FrameworkA"),
            TargetReference(projectPath: projectBPath, name: "FrameworkB"),
        ])
        let scheme = Scheme.test(buildAction: buildAction)

        let frameworkA = Target.test(name: "FrameworkA", product: .staticFramework)
        let frameworkB = Target.test(name: "FrameworkB", product: .staticFramework)
        let targets = [frameworkA, frameworkB]

        let projectA = Project.test(
            path: projectAPath,
            xcodeProjPath: xcodeProjAPath,
            targets: [frameworkA]
        )
        let projectB = Project.test(
            path: projectBPath,
            xcodeProjPath: xcodeProjBPath,
            targets: [frameworkB]
        )
        let graph = Graph.test(
            projects: [
                projectA.path: projectA,
                projectB.path: projectB,
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: [
                xcodeProjAPath: generatedProject(targets: targets, projectPath: "\(projectAPath)/project.xcodeproj"),
                xcodeProjBPath: generatedProject(targets: targets, projectPath: "\(projectBPath)/project.xcodeproj"),
            ]
        )

        // When
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildActionEntries.count, 2)

        let firstEntry = try XCTUnwrap(result.buildActionEntries[0])
        let firstBuildableReference = firstEntry.buildableReference
        XCTAssertEqual(firstEntry.buildFor, [.analyzing, .archiving, .profiling, .running, .testing])

        let secondEntry = try XCTUnwrap(result.buildActionEntries[1])
        let secondBuildableReference = secondEntry.buildableReference
        XCTAssertEqual(secondEntry.buildFor, [.analyzing, .archiving, .profiling, .running, .testing])

        XCTAssertEqual(firstBuildableReference.referencedContainer, "container:Projects/ProjectA/project.xcodeproj")
        XCTAssertEqual(firstBuildableReference.buildableName, "FrameworkA.framework")
        XCTAssertEqual(firstBuildableReference.blueprintName, "FrameworkA")
        XCTAssertEqual(firstBuildableReference.buildableIdentifier, "primary")

        XCTAssertEqual(secondBuildableReference.referencedContainer, "container:Projects/ProjectB/project.xcodeproj")
        XCTAssertEqual(secondBuildableReference.buildableName, "FrameworkB.framework")
        XCTAssertEqual(secondBuildableReference.blueprintName, "FrameworkB")
        XCTAssertEqual(secondBuildableReference.buildableIdentifier, "primary")

        XCTAssertEqual(result.parallelizeBuild, true)
        XCTAssertEqual(result.buildImplicitDependencies, true)
    }

    func test_schemeBuildAction_with_executionAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let target = Target.test(name: "App", product: .app)

        let preAction = ExecutionAction(
            title: "Pre Action",
            scriptText: "echo Pre Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )
        let postAction = ExecutionAction(
            title: "Post Action",
            scriptText: "echo Post Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )
        let buildAction = BuildAction.test(
            targets: [TargetReference(projectPath: projectPath, name: "App")],
            preActions: [preAction],
            postActions: [postAction]
        )

        let scheme = Scheme.test(name: "App", shared: true, buildAction: buildAction)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        // Pre Action
        XCTAssertEqual(got?.preActions.first?.title, "Pre Action")
        XCTAssertEqual(got?.preActions.first?.scriptText, "echo Pre Actions")
        XCTAssertEqual(got?.preActions.first?.shellToInvoke, "/bin/sh")

        let preBuildableReference = got?.preActions.first?.environmentBuildable

        XCTAssertEqual(preBuildableReference?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(preBuildableReference?.buildableName, "App.app")
        XCTAssertEqual(preBuildableReference?.blueprintName, "App")
        XCTAssertEqual(preBuildableReference?.buildableIdentifier, "primary")

        // Post Action
        XCTAssertEqual(got?.postActions.first?.title, "Post Action")
        XCTAssertEqual(got?.postActions.first?.scriptText, "echo Post Actions")
        XCTAssertEqual(got?.postActions.first?.shellToInvoke, "/bin/sh")

        let postBuildableReference = got?.postActions.first?.environmentBuildable

        XCTAssertEqual(postBuildableReference?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(postBuildableReference?.buildableName, "App.app")
        XCTAssertEqual(postBuildableReference?.blueprintName, "App")
        XCTAssertEqual(postBuildableReference?.buildableIdentifier, "primary")
    }

    func test_schemeBuildAction_execution_action_with_nil_target_does_not_synthesize_environmentBuildable() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let target = Target.test(name: "App", product: .app)

        let postAction = ExecutionAction(
            title: "Custom post-action",
            scriptText: "echo hi",
            target: nil,
            shellPath: nil
        )
        let buildAction = BuildAction.test(
            targets: [TargetReference(projectPath: projectPath, name: "App")],
            postActions: [postAction]
        )
        let scheme = Scheme.test(name: "App", shared: true, buildAction: buildAction)
        let project = Project.test(path: projectPath, xcodeProjPath: xcodeProjPath, targets: [target])
        let graph = Graph.test(projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        XCTAssertNil(got?.postActions.first?.environmentBuildable)
    }

    func test_schemeBuildAction_execution_action_with_unresolvable_target_does_not_synthesize_environmentBuildable() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let app = Target.test(name: "App", product: .app)
        let postAction = ExecutionAction(
            title: "Post Action",
            scriptText: "echo bye",
            target: TargetReference(projectPath: projectPath, name: "DoesNotExist"),
            shellPath: nil
        )
        let buildAction = BuildAction.test(
            targets: [TargetReference(projectPath: projectPath, name: "App")],
            postActions: [postAction]
        )
        let scheme = Scheme.test(name: "App", shared: true, buildAction: buildAction)
        let project = Project.test(path: projectPath, xcodeProjPath: xcodeProjPath, targets: [app])
        let graph = Graph.test(projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        XCTAssertNil(got?.postActions.first?.environmentBuildable)
    }

    func test_buildAction_parallelizedBuild() throws {
        // Given
        let schemeA = Scheme(
            name: "SchemeA",
            buildAction: BuildAction(
                targets: [],
                parallelizeBuild: true
            )
        )
        let schemeB = Scheme(
            name: "SchemeB",
            buildAction: BuildAction(
                targets: [],
                parallelizeBuild: false
            )
        )
        let project = Project.test(schemes: [schemeA, schemeB])
        let generatedProject = generatedProject(targets: Array(project.targets.values))
        let graph = Graph.test(projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let (schemeDescriptors, _) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject,
            graphTraverser: graphTraverser
        )

        // Then
        let buildActions = schemeDescriptors.compactMap(\.xcScheme.buildAction)
        XCTAssertEqual(buildActions.map(\.parallelizeBuild), [
            true,
            false,
        ])
    }

    func test_buildAction_runPostActionsOnFailure() throws {
        // Given
        let schemeA = Scheme(
            name: "SchemeA",
            buildAction: BuildAction(
                targets: [],
                runPostActionsOnFailure: true
            )
        )
        let schemeB = Scheme(
            name: "SchemeB",
            buildAction: BuildAction(
                targets: [],
                runPostActionsOnFailure: false
            )
        )
        let project = Project.test(schemes: [schemeA, schemeB])
        let generatedProject = generatedProject(targets: Array(project.targets.values))
        let graph = Graph.test(projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let (schemeDescriptors, _) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject,
            graphTraverser: graphTraverser
        )

        // Then
        // `runPostActionsOnFailure` is omitted when not enabled (Xcode automatically removes it)
        let buildActions = schemeDescriptors.compactMap(\.xcScheme.buildAction)
        XCTAssertEqual(buildActions.map(\.runPostActionsOnFailure), [
            true,
            nil,
        ])
    }

    func test_buildAction_workspaceScheme_executionActionTargetContainerPath() throws {
        // Given
        let workspacePath = try AbsolutePath(validating: "/workspace")
        let projectPath = workspacePath.appending(components: ["Projects", "Project"])
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let target = Target.test(name: "App", product: .app)

        let preAction = ExecutionAction(
            title: "Pre Action",
            scriptText: "echo Pre Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: nil
        )
        let buildAction = BuildAction.test(
            targets: [TargetReference(projectPath: projectPath, name: "App")],
            preActions: [preAction],
            postActions: []
        )

        let scheme = Scheme.test(name: "App", shared: true, buildAction: buildAction)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: workspacePath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        // Pre Action

        let preBuildableReference = try XCTUnwrap(got?.preActions.first?.environmentBuildable)

        XCTAssertEqual(preBuildableReference.referencedContainer, "container:Projects/Project/Project.xcodeproj")
        XCTAssertEqual(preBuildableReference.buildableName, "App.app")
        XCTAssertEqual(preBuildableReference.blueprintName, "App")
        XCTAssertEqual(preBuildableReference.buildableIdentifier, "primary")
    }

    // MARK: - Test Action Tests

    func test_schemeTestAction_when_testsTarget() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testAction = TestAction.test(
            targets: [
                TestableTarget(
                    target: TargetReference(projectPath: project.path, name: "AppTests"),
                    simulatedLocation: .reference("Rio de Janeiro, Brazil")
                ),
            ],
            arguments: nil
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let generatedProjects = createGeneratedProjects(projects: [project])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertNil(result.macroExpansion)
        let testable = try XCTUnwrap(result.testables.first)
        let buildableReference = testable.buildableReference

        XCTAssertEqual(testable.skipped, false)
        XCTAssertEqual(testable.locationScenarioReference?.referenceType, "1")
        XCTAssertEqual(testable.locationScenarioReference?.identifier, "Rio de Janeiro, Brazil")
        XCTAssertEqual(buildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(buildableReference.blueprintName, "AppTests")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")
    }

    func test_schemeTestAction_gpxSimulatedLocation() throws {
        // Given
        let workspacePath = try AbsolutePath(validating: "/somepath/Workspace")
        let projectPath = workspacePath.appending(components: ["Projects", "Project"])
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let gpxPath = projectPath.appending(
            try RelativePath(validating: "Resources/TestLocation.gpx")
        )
        let testAction = TestAction.test(
            targets: [
                TestableTarget(
                    target: TargetReference(projectPath: projectPath, name: "AppTests"),
                    simulatedLocation: .gpxFile(gpxPath)
                ),
            ],
            arguments: nil
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target, testTarget]
        )
        let graph = Graph.test(
            path: workspacePath,
            workspace: .test(
                path: workspacePath,
                xcWorkspacePath: workspacePath.appending(component: "Workspace.xcworkspace")
            ),
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: workspacePath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        let testable = try XCTUnwrap(result.testables.first)
        // Path should be relative to the .xcworkspace bundle path itself.
        XCTAssertEqual(
            testable.locationScenarioReference?.identifier,
            "../Projects/Project/Resources/TestLocation.gpx"
        )
        XCTAssertEqual(testable.locationScenarioReference?.referenceType, "0")
    }

    func test_schemeTestAction_with_expandVariable() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: project.path, name: "AppTests"))],
            arguments: nil,
            expandVariableFromTarget: TargetReference(projectPath: project.path, name: "App")
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let generatedProjects = createGeneratedProjects(projects: [project])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        let testable = try XCTUnwrap(result.testables.first)
        let buildableReference = testable.buildableReference

        XCTAssertEqual(result.macroExpansion?.buildableName, "App.app")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "App")
        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")

        XCTAssertEqual(testable.skipped, false)

        XCTAssertEqual(buildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(buildableReference.blueprintName, "AppTests")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")
    }

    func test_schemeLaunchAction_with_expandVariable() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)

        let runAction = RunAction.test(
            executable: TargetReference(projectPath: projectPath, name: "App"),
            filePath: projectPath,
            expandVariableFromTarget: TargetReference(projectPath: projectPath, name: "Framework")
        )
        let scheme = Scheme.test(name: "Scheme", runAction: runAction)
        let project = Project.test(targets: [app, framework], schemes: [scheme])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: projectPath): [
                    .target(name: framework.name, path: projectPath),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)

        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")

        XCTAssertEqual(result.macroExpansion?.buildableName, "Framework.framework")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "Framework")
        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")
    }

    func test_schemeLaunchAction_with_customWorkingDirectoryEnabled() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)

        let runAction = RunAction.test(
            executable: TargetReference(projectPath: projectPath, name: "App"),
            filePath: projectPath,
            customWorkingDirectory: projectPath,
            useCustomWorkingDirectory: true
        )
        let scheme = Scheme.test(name: "Scheme", runAction: runAction)
        let project = Project.test(targets: [app, framework], schemes: [scheme])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: projectPath): [
                    .target(name: framework.name, path: projectPath),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.customWorkingDirectory, projectPath.pathString)
        XCTAssertEqual(result.useCustomWorkingDirectory, true)
    }

    func test_schemeLaunchAction_with_launchStyle() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)

        let runAction = RunAction.test(
            executable: TargetReference(projectPath: projectPath, name: "App"),
            filePath: projectPath,
            expandVariableFromTarget: TargetReference(projectPath: projectPath, name: "Framework"),
            launchStyle: .waitForExecutableToBeLaunched
        )
        let scheme = Scheme.test(name: "Scheme", runAction: runAction)
        let project = Project.test(targets: [app, framework], schemes: [scheme])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: projectPath): [
                    .target(name: framework.name, path: projectPath),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)

        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.launchStyle, .wait)

        XCTAssertEqual(result.macroExpansion?.buildableName, "Framework.framework")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "Framework")
        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")
    }

    func test_schemeLaunchAction_with_appClips() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)

        let runAction = RunAction.test(
            executable: TargetReference(projectPath: projectPath, name: "App"),
            filePath: projectPath,
            expandVariableFromTarget: TargetReference(projectPath: projectPath, name: "Framework"),
            launchStyle: .waitForExecutableToBeLaunched,
            appClipInvocationURL: URL(string: "https://app-clips.com/example")
        )
        let scheme = Scheme.test(name: "Scheme", runAction: runAction)
        let project = Project.test(targets: [app, framework], schemes: [scheme])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: projectPath): [
                    .target(name: framework.name, path: projectPath),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)

        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.launchStyle, .wait)
        XCTAssertEqual(result.appClipInvocationURLString, "https://app-clips.com/example")

        XCTAssertEqual(result.macroExpansion?.buildableName, "Framework.framework")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "Framework")
        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")
    }

    func test_schemeTestAction_with_codeCoverageTargets() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            coverage: true,
            codeCoverageTargets: [TargetReference(projectPath: projectPath, name: "App")]
        )
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])

        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)

        let project = Project.test(path: projectPath, targets: [target, testTarget])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        let codeCoverageTargetsBuildableReference = try XCTUnwrap(result.codeCoverageTargets)
        XCTAssertEqual(result.onlyGenerateCoverageForSpecifiedTargets, true)
        XCTAssertEqual(codeCoverageTargetsBuildableReference.count, 1)
        XCTAssertEqual(codeCoverageTargetsBuildableReference.first?.buildableName, "App.app")
    }

    func test_schemeTestAction_when_notTestsTarget() throws {
        // Given
        let scheme = Scheme.test()
        let project = Project.test()
        let generatedProject = GeneratedProject.test()
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: [project.path: generatedProject]
        )

        // When
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, false)
        XCTAssertNil(result.macroExpansion)
        XCTAssertEqual(result.testables.count, 0)
    }

    func test_schemeTestAction_when_usingTestPlans() throws {
        // Given
        let project = Project.test()
        let planPath = try AbsolutePath(validating: "folder/Plan.xctestplan", relativeTo: project.path)
        let planList = [TestPlan(path: planPath, testTargets: [], isDefault: true)]
        let scheme = Scheme.test(testAction: TestAction.test(testPlans: planList))
        let generatedProject = GeneratedProject.test()
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: [project.path: generatedProject]
        )

        // When
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.testPlans?.count, 1)
        XCTAssertEqual(result.testPlans?.first?.reference, "container:folder/Plan.xctestplan")
    }

    func test_generateProjectSchemes_carries_tags_into_testPlan_descriptors() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let plan = TestPlan(
            path: projectPath.appending(component: "UnitTests.xctestplan"),
            testTargets: [
                TestableTarget.test(
                    target: TargetReference(projectPath: projectPath, name: "AppTests"),
                    selectedTags: [".contract"],
                    skippedTags: [".slow"]
                ),
            ],
            isDefault: true,
            kind: .generated
        )
        let scheme = Scheme.test(testAction: TestAction.test(testPlans: [plan]))
        let project = Project.test(path: projectPath, targets: [target, testTarget], schemes: [scheme])
        let graphTraverser = GraphTraverser(graph: Graph.test(projects: [project.path: project]))

        // When
        let (_, sideEffects) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject(
                targets: Array(project.targets.values),
                projectPath: project.xcodeProjPath.pathString
            ),
            graphTraverser: graphTraverser
        )

        // Then
        let descriptor = try XCTUnwrap(sideEffects.compactMap { sideEffect -> TestPlanDescriptor? in
            guard case let .testPlan(descriptor) = sideEffect else { return nil }
            return descriptor
        }.first)
        XCTAssertEqual(descriptor.testTargets.first?.selectedTags, [".contract"])
        XCTAssertEqual(descriptor.testTargets.first?.skippedTags, [".slow"])
    }

    func test_generateProjectSchemes_rejects_duplicate_generated_test_plan_paths() throws {
        // Given: two schemes targeting the same generated test plan path
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let sharedPath = projectPath.appending(component: "UnitTests.xctestplan")
        let plan = TestPlan(
            path: sharedPath,
            testTargets: [
                TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests")),
            ],
            isDefault: true,
            kind: .generated
        )
        let schemeA = Scheme.test(name: "A", testAction: TestAction.test(testPlans: [plan]))
        let schemeB = Scheme.test(name: "B", testAction: TestAction.test(testPlans: [plan]))
        let project = Project.test(
            path: projectPath,
            targets: [target, testTarget],
            schemes: [schemeA, schemeB]
        )
        let graph = Graph.test(projects: [project.path: project])
        let graphTraverser = GraphTraverser(graph: graph)

        // When / Then
        XCTAssertThrowsError(
            try subject.generateProjectSchemes(
                project: project,
                generatedProject: generatedProject(
                    targets: Array(project.targets.values),
                    projectPath: project.xcodeProjPath.pathString
                ),
                graphTraverser: graphTraverser
            )
        ) { error in
            XCTAssertEqual(
                error as? SchemeDescriptorsGeneratorError,
                .duplicateGeneratedTestPlanPath(sharedPath)
            )
        }
    }

    func test_schemeTestAction_when_usingTestPlans_with_disabled_attachDebugger() throws {
        // Given
        let project = Project.test()
        let planPath = try AbsolutePath(validating: "folder/Plan.xctestplan", relativeTo: project.path)
        let planList = [TestPlan(path: planPath, testTargets: [], isDefault: true)]
        let scheme = Scheme.test(testAction: TestAction.test(attachDebugger: false, testPlans: planList))
        let generatedProject = GeneratedProject.test()
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // Then
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: [project.path: generatedProject]
        )

        // When
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.IDEFoundation.Launcher.PosixSpawn")
        XCTAssertEqual(result.testPlans?.count, 1)
        XCTAssertEqual(result.testPlans?.first?.reference, "container:folder/Plan.xctestplan")
    }

    func test_schemeTestAction_with_testable_info() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testableTarget = TestableTarget(
            target: TargetReference(projectPath: project.path, name: "AppTests"),
            skipped: false,
            parallelization: .all,
            randomExecutionOrdering: true
        )
        let testAction = TestAction.test(targets: [testableTarget])
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: project.path, name: "App")])

        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")

        // Then
        let testableTargetReference = result.testables[0]
        XCTAssertEqual(testableTargetReference.skipped, false)
        XCTAssertEqual(testableTargetReference.parallelization, .all)
        XCTAssertEqual(testableTargetReference.randomExecutionOrdering, true)
    }

    func test_schemeTestAction_with_disabled_attachDebugger() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: project.path, name: "AppTests"))],
            attachDebugger: false
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let generatedProjects = createGeneratedProjects(projects: [project])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.IDEFoundation.Launcher.PosixSpawn")
    }

    func test_schemeTestAction_with_preferredScreenCaptureFormat() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppUITests", product: .uiTests)

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            preferredScreenCaptureFormat: .screenshots
        )
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])

        let scheme = Scheme.test(name: "AppUITests", shared: true, buildAction: buildAction, testAction: testAction)

        let project = Project.test(path: projectPath, targets: [target, testTarget])
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.preferredScreenCaptureFormat, .screenshots)
    }

    func test_schemeBuildAction() throws {
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: project.path, name: "AppTests"))],
            arguments: nil
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let generatedProjects = createGeneratedProjects(projects: [project])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )

        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertNil(result.macroExpansion)
        let testable = try XCTUnwrap(result.testables.first)
        let buildableReference = testable.buildableReference

        XCTAssertEqual(testable.skipped, false)
        XCTAssertEqual(buildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(buildableReference.blueprintName, "AppTests")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")
    }

    func test_schemeTestAction_with_executionAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let preAction = ExecutionAction(
            title: "Pre Action",
            scriptText: "echo Pre Actions",
            target: TargetReference(projectPath: projectPath, name: "AppTests"),
            shellPath: "/bin/sh"
        )
        let postAction = ExecutionAction(
            title: "Post Action",
            scriptText: "echo Post Actions",
            target: TargetReference(projectPath: projectPath, name: "AppTests"),
            shellPath: "/bin/sh"
        )
        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            preActions: [preAction],
            postActions: [postAction],
            language: "es",
            region: "ES"
        )

        let scheme = Scheme.test(name: "AppTests", shared: true, testAction: testAction)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(components: "Project.xcodeproj"),
            targets: [testTarget]
        )

        let generatedProjects = createGeneratedProjects(projects: [project])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        // Pre Action
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.language, "es")
        XCTAssertEqual(result.region, "ES")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")

        XCTAssertEqual(result.preActions.first?.title, "Pre Action")
        XCTAssertEqual(result.preActions.first?.scriptText, "echo Pre Actions")
        XCTAssertEqual(result.preActions.first?.shellToInvoke, "/bin/sh")

        let preBuildableReference = try XCTUnwrap(result.preActions.first?.environmentBuildable)

        XCTAssertEqual(preBuildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(preBuildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(preBuildableReference.blueprintName, "AppTests")
        XCTAssertEqual(preBuildableReference.buildableIdentifier, "primary")

        // Post Action
        XCTAssertEqual(result.postActions.first?.title, "Post Action")
        XCTAssertEqual(result.postActions.first?.scriptText, "echo Post Actions")
        XCTAssertEqual(result.postActions.first?.shellToInvoke, "/bin/sh")

        let postBuildableReference = try XCTUnwrap(result.postActions.first?.environmentBuildable)

        XCTAssertEqual(postBuildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(postBuildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(postBuildableReference.blueprintName, "AppTests")
        XCTAssertEqual(postBuildableReference.buildableIdentifier, "primary")
    }

    func test_schemeTestAction_when_testsTarget_with_skippedTests() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: project.path, name: "AppTests"))],
            arguments: nil,
            skippedTests: ["AppTests/test_twoPlusTwo_isFour"]
        )

        let scheme = Scheme.test(name: "AppTests", testAction: testAction)
        let generatedProjects = createGeneratedProjects(projects: [project])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: generatedProjects
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertNil(result.macroExpansion)
        let testable = try XCTUnwrap(result.testables.first)
        let buildableReference = testable.buildableReference

        XCTAssertEqual(testable.skipped, false)
        XCTAssertEqual(buildableReference.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "AppTests.xctest")
        XCTAssertEqual(buildableReference.blueprintName, "AppTests")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")
        XCTAssertEqual(testable.skippedTests, [XCScheme.TestItem(identifier: "AppTests/test_twoPlusTwo_isFour")])
    }

    // MARK: - Launch Action Tests

    func test_schemeLaunchAction() throws {
        // Given
        let workspacePath = try AbsolutePath(validating: "/somepath/Workspace")
        let projectPath = workspacePath.appending(try RelativePath(validating: "Projects/Project"))
        let environmentVariables = [
            "env1": EnvironmentVariable(value: "1", isEnabled: true),
            "env2": EnvironmentVariable(value: "2", isEnabled: true),
            "env3": EnvironmentVariable(value: "3", isEnabled: true),
            "env4": EnvironmentVariable(value: "4", isEnabled: true),
        ]
        let launchArguments = [
            LaunchArgument(name: "arg1", isEnabled: true),
            LaunchArgument(name: "arg2", isEnabled: true),
            LaunchArgument(name: "arg3", isEnabled: false),
            LaunchArgument(name: "arg4", isEnabled: true),
        ]

        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let runAction = RunAction.test(
            configurationName: "Release",
            customLLDBInitFile: workspacePath.appending(try RelativePath(validating: "Projects/etc/path/to/lldbinit")),
            executable: TargetReference(projectPath: projectPath, name: "App"),
            arguments: Arguments(environmentVariables: environmentVariables, launchArguments: launchArguments),
            options: .init(
                language: "pl",
                storeKitConfigurationPath: projectPath.appending(
                    try RelativePath(validating: "nested/configuration/configuration.storekit")
                ),
                simulatedLocation: .reference("New York, NY, USA"),
                enableGPUFrameCaptureMode: .metal
            )
        )

        let scheme = Scheme.test(buildAction: buildAction, runAction: runAction)

        let app = Target.test(name: "App", product: .app, environmentVariables: environmentVariables)

        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [app]
        )
        let graph = Graph.test(
            path: workspacePath,
            workspace: .test(
                path: workspacePath,
                xcWorkspacePath: workspacePath.appending(component: "Workspace.xcworkspace")
            ),
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: workspacePath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertNil(result.macroExpansion)

        let buildableReference = try XCTUnwrap(result.runnable?.buildableReference)

        XCTAssertEqual(result.buildConfiguration, "Release")
        XCTAssertEqual(result.commandlineArguments, XCScheme.CommandLineArguments(arguments: [
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg1", enabled: true),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg2", enabled: true),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg3", enabled: false),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg4", enabled: true),
        ]))
        XCTAssertEqual(result.environmentVariables, [
            XCScheme.EnvironmentVariable(variable: "env1", value: "1", enabled: true),
            XCScheme.EnvironmentVariable(variable: "env2", value: "2", enabled: true),
            XCScheme.EnvironmentVariable(variable: "env3", value: "3", enabled: true),
            XCScheme.EnvironmentVariable(variable: "env4", value: "4", enabled: true),
        ])
        XCTAssertNil(result.askForAppToLaunch)
        XCTAssertNil(result.launchAutomaticallySubstyle)
        XCTAssertEqual(result.customLLDBInitFile, "$(SRCROOT)/../etc/path/to/lldbinit")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(buildableReference.referencedContainer, "container:Projects/Project/Project.xcodeproj")
        XCTAssertEqual(buildableReference.buildableName, "App.app")
        XCTAssertEqual(buildableReference.blueprintName, "App")
        XCTAssertEqual(buildableReference.buildableIdentifier, "primary")
        XCTAssertEqual(
            result.storeKitConfigurationFileReference,
            .init(identifier: "../Projects/Project/nested/configuration/configuration.storekit")
        )
        XCTAssertEqual(result.locationScenarioReference?.referenceType, "1")
        XCTAssertEqual(result.locationScenarioReference?.identifier, "New York, NY, USA")
        XCTAssertEqual(result.language, "pl")
    }

    func test_schemeLaunchAction_storeKitConfigurationPath_withSiblingWorkspaceAndProject() throws {
        // Given
        // Workspace and project are siblings at the repo root
        let repoRoot = try AbsolutePath(validating: "/repo")
        let projectPath = repoRoot.appending(components: ["iOS", "App"])

        let runAction = RunAction.test(
            configurationName: "Debug",
            executable: TargetReference(projectPath: projectPath, name: "App"),
            options: .init(
                storeKitConfigurationPath: projectPath.appending(
                    try RelativePath(validating: "Resources/Products.storekit")
                )
            )
        )
        let scheme = Scheme.test(
            buildAction: BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            runAction: runAction
        )

        let app = Target.test(name: "App", product: .app)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "App.xcodeproj"),
            targets: [app]
        )
        let graph = Graph.test(
            path: repoRoot,
            workspace: .test(
                path: repoRoot,
                xcWorkspacePath: repoRoot.appending(component: "Workspace.xcworkspace")
            ),
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: repoRoot,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        // Path should be relative to the .xcworkspace bundle path itself.
        XCTAssertEqual(
            result.storeKitConfigurationFileReference,
            .init(identifier: "../iOS/App/Resources/Products.storekit")
        )
    }

    func test_schemeLaunchAction_gpxSimulatedLocation() throws {
        // Given
        let workspacePath = try AbsolutePath(validating: "/somepath/Workspace")
        let projectPath = workspacePath.appending(components: ["Projects", "Project"])

        let gpxPath = projectPath.appending(
            try RelativePath(validating: "Resources/MyLocation.gpx")
        )
        let runAction = RunAction.test(
            configurationName: "Debug",
            executable: TargetReference(projectPath: projectPath, name: "App"),
            options: .init(
                simulatedLocation: .gpxFile(gpxPath)
            )
        )
        let scheme = Scheme.test(
            buildAction: BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")]),
            runAction: runAction
        )

        let app = Target.test(name: "App", product: .app)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [app]
        )
        let graph = Graph.test(
            path: workspacePath,
            workspace: .test(
                path: workspacePath,
                xcWorkspacePath: workspacePath.appending(component: "Workspace.xcworkspace")
            ),
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: workspacePath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        // Path should be relative to the .xcworkspace bundle path itself.
        XCTAssertEqual(
            result.locationScenarioReference?.identifier,
            "../Projects/Project/Resources/MyLocation.gpx"
        )
        XCTAssertEqual(result.locationScenarioReference?.referenceType, "0")
    }

    func test_schemeLaunchAction_argumentsOrder() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let launchArguments = [
            LaunchArgument(name: "arg4", isEnabled: true),
            LaunchArgument(name: "arg2", isEnabled: false),
            LaunchArgument(name: "arg1", isEnabled: false),
            LaunchArgument(name: "arg3", isEnabled: false),
        ]

        let runAction = RunAction.test(
            configurationName: "Release",
            executable: TargetReference(projectPath: projectPath, name: "App"),
            arguments: Arguments(launchArguments: launchArguments)
        )
        let scheme = Scheme.test(runAction: runAction)

        let app = Target.test(name: "App", product: .app)

        let project = Project.test(path: projectPath, targets: [app])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")

        XCTAssertEqual(result.commandlineArguments, XCScheme.CommandLineArguments(arguments: [
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg4", enabled: true),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg2", enabled: false),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg1", enabled: false),
            XCScheme.CommandLineArguments.CommandLineArgument(name: "arg3", enabled: false),
        ]))
    }

    func test_schemeLaunchAction_when_notRunnableTarget() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "Library", platform: .iOS, product: .dynamicLibrary)

        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "Library")])
        let launchAction = RunAction.test(
            configurationName: "Debug",
            filePath: "/usr/bin/foo",
            diagnosticsOptions: SchemeDiagnosticsOptions(mainThreadCheckerEnabled: true)
        )

        let scheme = Scheme.test(name: "Library", buildAction: buildAction, runAction: launchAction)
        let project = Project.test(path: projectPath, targets: [target])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertNil(result.runnable?.buildableReference)
        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.pathRunnable?.filePath, "/usr/bin/foo")
        XCTAssertFalse(result.disableMainThreadChecker)
        XCTAssertEqual(result.language, nil)
    }

    func test_schemeLaunchAction_with_path() throws {
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "Library", platform: .iOS, product: .dynamicLibrary)

        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "Library")])
        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "Library"))],
            diagnosticsOptions: SchemeDiagnosticsOptions(mainThreadCheckerEnabled: true)
        )

        let scheme = Scheme.test(name: "Library", buildAction: buildAction, testAction: testAction, runAction: nil)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertNil(result.runnable?.buildableReference)

        XCTAssertEqual(result.buildConfiguration, "Debug")
        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableName, "libLibrary.dylib")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "Library")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")
        XCTAssertFalse(result.disableMainThreadChecker)
    }

    func test_schemeLaunchAction_with_executionAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let target = Target.test(name: "App")

        let preAction = ExecutionAction(
            title: "Pre Action",
            scriptText: "echo Pre Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )
        let postAction = ExecutionAction(
            title: "Post Action",
            scriptText: "echo Post Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )

        let launchAction = RunAction.test(
            preActions: [preAction],
            postActions: [postAction],
            executable: TargetReference(projectPath: projectPath, name: "App")
        )

        let scheme = Scheme.test(
            runAction: launchAction
        )
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")

        // Then
        XCTAssertEqual(got?.preActions.first?.title, "Pre Action")
        XCTAssertEqual(got?.preActions.first?.scriptText, "echo Pre Actions")
        XCTAssertEqual(got?.preActions.first?.shellToInvoke, "/bin/sh")
        XCTAssertEqual(got?.postActions.first?.title, "Post Action")
        XCTAssertEqual(got?.postActions.first?.scriptText, "echo Post Actions")
        XCTAssertEqual(got?.postActions.first?.shellToInvoke, "/bin/sh")
    }

    func test_schemeLaunchAction_with_disabled_attachDebugger() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let runAction = RunAction.test(
            configurationName: "Release",
            attachDebugger: false,
            executable: TargetReference(projectPath: projectPath, name: "App")
        )
        let scheme = Scheme.test(buildAction: buildAction, runAction: runAction)
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [app]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.IDEFoundation.Launcher.PosixSpawn")
    }

    func test_schemeLaunchAction_without_explicit_runAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let scheme = Scheme.test(buildAction: buildAction, runAction: nil)
        let app = Target.test(name: "App", product: .app)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [app]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
    }

    func test_schemeLaunchAction_for_app_extension() throws {
        // Given
        let path = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let app = Target.test(name: "App", product: .app)
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let buildAction = BuildAction.test(targets: [
            TargetReference(projectPath: path, name: appExtension.name),
            TargetReference(projectPath: path, name: app.name),
        ])
        let runAction = RunAction.test(executable: TargetReference(projectPath: path, name: app.name))
        let extensionScheme = Scheme.test(buildAction: buildAction, runAction: runAction)
        let project = Project.test(
            path: path,
            targets: [app, appExtension],
            schemes: [
                extensionScheme,
            ]
        )

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: appExtension.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: extensionScheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertNil(result.askForAppToLaunch)
        XCTAssertNil(result.launchAutomaticallySubstyle)
    }

    func test_schemeLaunchAction_for_app_extension_with_disabled_attachDebugger() throws {
        // Given
        let path = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let app = Target.test(name: "App", product: .app)
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let buildAction = BuildAction.test(targets: [
            TargetReference(projectPath: path, name: appExtension.name),
            TargetReference(projectPath: path, name: app.name),
        ])
        let runAction = RunAction.test(
            attachDebugger: false,
            executable: TargetReference(projectPath: path, name: app.name)
        )
        let extensionScheme = Scheme.test(buildAction: buildAction, runAction: runAction)
        let project = Project.test(
            path: path,
            targets: [app, appExtension],
            schemes: [
                extensionScheme,
            ]
        )

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: appExtension.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: extensionScheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.IDEFoundation.Launcher.PosixSpawn")
        XCTAssertNil(result.askForAppToLaunch)
        XCTAssertNil(result.launchAutomaticallySubstyle)
    }

    func test_schemeLaunchAction_for_app_extension_without_explicit_executable() throws {
        // Given
        let path = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let buildAction = BuildAction.test(targets: [
            TargetReference(projectPath: path, name: appExtension.name),
        ])
        let extensionScheme = Scheme.test(buildAction: buildAction, runAction: nil)
        let project = Project.test(
            path: path,
            targets: [appExtension],
            schemes: [
                extensionScheme,
            ]
        )

        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: extensionScheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.selectedDebuggerIdentifier, "")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.IDEFoundation.Launcher.PosixSpawn")
        XCTAssertEqual(result.askForAppToLaunch, true)
        XCTAssertEqual(result.launchAutomaticallySubstyle, "2")
    }

    func test_schemeLaunchAction_askForAppToLaunch() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let target = Target.test(name: "App", product: .app)
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let runAction = RunAction.test(
            executable: TargetReference(projectPath: projectPath, name: "App"),
            askForAppToLaunch: true
        )
        let scheme = Scheme.test(buildAction: buildAction, runAction: runAction)
        let project = Project.test(
            path: projectPath,
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeLaunchAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.askForAppToLaunch, true)
        XCTAssertEqual(result.launchAutomaticallySubstyle, "2")
        XCTAssertEqual(result.selectedLauncherIdentifier, "Xcode.DebuggerFoundation.Launcher.LLDB")
        XCTAssertEqual(result.selectedDebuggerIdentifier, "Xcode.DebuggerFoundation.Debugger.LLDB")
    }

    // MARK: - Profile Action Tests

    func test_schemeProfileAction_when_runnableTarget() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)

        let scheme = makeProfileActionScheme()
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        let buildable = try XCTUnwrap(result.buildableProductRunnable?.buildableReference)

        XCTAssertNil(result.macroExpansion)
        XCTAssertEqual(result.buildableProductRunnable?.runnableDebuggingMode, "0")
        XCTAssertEqual(buildable.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildable.buildableName, target.productNameWithExtension)
        XCTAssertEqual(buildable.blueprintName, target.name)
        XCTAssertEqual(buildable.buildableIdentifier, "primary")

        XCTAssertEqual(result.buildConfiguration, "Beta Release")
        XCTAssertEqual(result.preActions, [])
        XCTAssertEqual(result.postActions, [])
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertEqual(result.savedToolIdentifier, "")
        XCTAssertEqual(result.ignoresPersistentStateOnLaunch, false)
        XCTAssertEqual(result.useCustomWorkingDirectory, false)
        XCTAssertEqual(result.debugDocumentVersioning, true)
        XCTAssertNil(result.commandlineArguments)
        XCTAssertNil(result.environmentVariables)
        XCTAssertEqual(result.enableTestabilityWhenProfilingTests, true)
    }

    func test_schemeProfileAction_when_notRunnableTarget() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "Library", platform: .iOS, product: .dynamicLibrary)

        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "Library")])
        let testAction = TestAction
            .test(targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "Library"))])
        let profileAction = ProfileAction.test(configurationName: "Beta Release", executable: nil)
        let scheme = Scheme.test(
            name: "Library",
            buildAction: buildAction,
            testAction: testAction,
            runAction: nil,
            profileAction: profileAction
        )

        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        let buildable = result.buildableProductRunnable?.buildableReference

        XCTAssertNil(buildable)
        XCTAssertEqual(result.buildConfiguration, "Beta Release")
        XCTAssertEqual(result.preActions, [])
        XCTAssertEqual(result.postActions, [])
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertEqual(result.savedToolIdentifier, "")
        XCTAssertEqual(result.ignoresPersistentStateOnLaunch, false)
        XCTAssertEqual(result.useCustomWorkingDirectory, false)
        XCTAssertEqual(result.debugDocumentVersioning, true)
        XCTAssertNil(result.commandlineArguments)
        XCTAssertNil(result.environmentVariables)
        XCTAssertEqual(result.enableTestabilityWhenProfilingTests, true)

        XCTAssertEqual(result.macroExpansion?.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(result.macroExpansion?.buildableName, "libLibrary.dylib")
        XCTAssertEqual(result.macroExpansion?.blueprintName, "Library")
        XCTAssertEqual(result.macroExpansion?.buildableIdentifier, "primary")
    }

    func test_schemeProfileAction_when_contains_launch_arguments() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)

        let scheme = makeProfileActionScheme(Arguments(launchArguments: [LaunchArgument(name: "something", isEnabled: true)]))
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        let buildable = try XCTUnwrap(result.buildableProductRunnable?.buildableReference)

        XCTAssertNil(result.macroExpansion)
        XCTAssertEqual(result.buildableProductRunnable?.runnableDebuggingMode, "0")
        XCTAssertEqual(buildable.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildable.buildableName, target.productNameWithExtension)
        XCTAssertEqual(buildable.blueprintName, target.name)
        XCTAssertEqual(buildable.buildableIdentifier, "primary")

        XCTAssertEqual(result.buildConfiguration, "Beta Release")
        XCTAssertEqual(result.preActions, [])
        XCTAssertEqual(result.postActions, [])
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, false)
        XCTAssertEqual(result.savedToolIdentifier, "")
        XCTAssertEqual(result.ignoresPersistentStateOnLaunch, false)
        XCTAssertEqual(result.useCustomWorkingDirectory, false)
        XCTAssertEqual(result.debugDocumentVersioning, true)
        XCTAssertEqual(
            result.commandlineArguments,
            XCScheme.CommandLineArguments(arguments: [.init(name: "something", enabled: true)])
        )
        XCTAssertEqual(result.environmentVariables, [])
        XCTAssertEqual(result.enableTestabilityWhenProfilingTests, true)
    }

    func test_defaultSchemeProfileAction_when_runActionIsSpecified() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)
        let appTargetReference = TargetReference(projectPath: projectPath, name: target.name)

        let buildAction = BuildAction.test(targets: [appTargetReference])
        let runAction = RunAction.test(
            executable: appTargetReference,
            arguments: Arguments(
                environmentVariables: ["SOME": EnvironmentVariable(value: "ENV", isEnabled: true)],
                launchArguments: [.init(name: "something", isEnabled: true)]
            )
        )
        let scheme = Scheme(name: "Scheme", buildAction: buildAction, runAction: runAction, profileAction: nil)
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        let buildable = try XCTUnwrap(result.buildableProductRunnable?.buildableReference)

        XCTAssertNil(result.macroExpansion)
        XCTAssertEqual(result.buildableProductRunnable?.runnableDebuggingMode, "0")
        XCTAssertEqual(buildable.referencedContainer, "container:Project.xcodeproj")
        XCTAssertEqual(buildable.buildableName, target.productNameWithExtension)
        XCTAssertEqual(buildable.blueprintName, target.name)
        XCTAssertEqual(buildable.buildableIdentifier, "primary")

        XCTAssertEqual(result.buildConfiguration, "Release")
        XCTAssertEqual(result.preActions, [])
        XCTAssertEqual(result.postActions, [])
        XCTAssertEqual(result.shouldUseLaunchSchemeArgsEnv, true)
        XCTAssertEqual(result.savedToolIdentifier, "")
        XCTAssertEqual(result.ignoresPersistentStateOnLaunch, false)
        XCTAssertEqual(result.useCustomWorkingDirectory, false)
        XCTAssertEqual(result.debugDocumentVersioning, true)
        XCTAssertNil(result.commandlineArguments)
        XCTAssertNil(result.environmentVariables)
    }

    func test_schemeProfileAction_with_executionAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let target = Target.test(name: "App")

        let preAction = ExecutionAction(
            title: "Pre Action",
            scriptText: "echo Pre Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )
        let postAction = ExecutionAction(
            title: "Post Action",
            scriptText: "echo Post Actions",
            target: TargetReference(projectPath: projectPath, name: "App"),
            shellPath: "/bin/sh"
        )
        let scheme = makeProfileActionScheme(
            preActions: [preAction],
            postActions: [postAction]
        )
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: xcodeProjPath,
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        XCTAssertEqual(got?.preActions.first?.title, "Pre Action")
        XCTAssertEqual(got?.preActions.first?.scriptText, "echo Pre Actions")
        XCTAssertEqual(got?.preActions.first?.shellToInvoke, "/bin/sh")
        XCTAssertEqual(got?.postActions.first?.title, "Post Action")
        XCTAssertEqual(got?.postActions.first?.scriptText, "echo Post Actions")
        XCTAssertEqual(got?.postActions.first?.shellToInvoke, "/bin/sh")
    }

    func test_schemeProfileAction_askForAppToLaunch() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)
        let appTargetReference = TargetReference(projectPath: projectPath, name: "App")
        let buildAction = BuildAction.test(targets: [appTargetReference])
        let profileAction = ProfileAction.test(
            executable: appTargetReference,
            askForAppToLaunch: true
        )
        let scheme = Scheme.test(
            name: "App",
            buildAction: buildAction,
            profileAction: profileAction
        )
        let project = Project.test(
            path: projectPath,
            xcodeProjPath: projectPath.appending(component: "Project.xcodeproj"),
            targets: [target]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeProfileAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: projectPath,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.askForAppToLaunch, true)
        XCTAssertEqual(result.launchAutomaticallySubstyle, "2")
    }

    // MARK: - Analyze Action Tests

    func test_schemeAnalyzeAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let analyzeAction = AnalyzeAction.test(configurationName: "Beta Release")
        let scheme = Scheme.test(buildAction: buildAction, analyzeAction: analyzeAction)

        let project = Project.test(path: projectPath, targets: [target])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeAnalyzeAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Beta Release")
    }

    func test_defaultSchemeArchiveAction() {
        let got = subject.defaultSchemeArchiveAction(for: .test())
        XCTAssertEqual(got.buildConfiguration, "Release")
        XCTAssertEqual(got.revealArchiveInOrganizer, true)
    }

    func test_schemeArchiveAction() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])
        let archiveAction = ArchiveAction.test(
            configurationName: "Beta Release",
            revealArchiveInOrganizer: true,
            customArchiveName: "App [Beta]"
        )
        let scheme = Scheme.test(buildAction: buildAction, archiveAction: archiveAction)

        let project = Project.test(path: projectPath, targets: [target])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeArchiveAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Beta Release")
        XCTAssertEqual(result.customArchiveName, "App [Beta]")
        XCTAssertEqual(result.revealArchiveInOrganizer, true)
    }

    func test_schemeArchiveAction_whenNoBuildActionSpecified() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", platform: .iOS, product: .app)
        let archiveAction = ArchiveAction.test(
            configurationName: "Beta Release",
            revealArchiveInOrganizer: true,
            customArchiveName: "App [Beta]"
        )
        let scheme = Scheme.test(
            buildAction: nil,
            archiveAction: archiveAction
        )

        let project = Project.test(path: projectPath, targets: [target])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeArchiveAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try XCTUnwrap(got)
        XCTAssertEqual(result.buildConfiguration, "Beta Release")
        XCTAssertEqual(result.customArchiveName, "App [Beta]")
        XCTAssertEqual(result.revealArchiveInOrganizer, true)
    }

    func test_schemeGenerationModes_customOnly() throws {
        // Given
        let app = Target.test(name: "App", product: .app)
        let framework = Target.test(name: "Framework", product: .framework)
        let unitTests = Target.test(name: "AppTests", product: .unitTests)
        let uiTests = Target.test(name: "AppUITests", product: .uiTests)
        let scheme = Scheme.test()
        let project = Project.test(targets: [app, framework, unitTests, uiTests], schemes: [scheme])

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: framework.name, path: project.path),
                ],
                .target(name: unitTests.name, path: project.path): [
                    .target(name: app.name, path: project.path),
                ],
                .target(name: uiTests.name, path: project.path): [
                    .target(name: app.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let (result, _) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject(targets: Array(project.targets.values)),
            graphTraverser: graphTraverser
        )

        // Then
        let schemes = result.map(\.xcScheme.name)
        XCTAssertEqual(schemes, [scheme.name])
    }

    func test_generate_appExtensionScheme() throws {
        let path = try AbsolutePath(validating: "/test")
        let app = Target.test(name: "App", product: .app)
        let appExtension = Target.test(name: "AppExtension", product: .appExtension)
        let appScheme = Scheme.test(buildAction: BuildAction(targets: [
            TargetReference(projectPath: path, name: app.name),
        ]))
        let extensionScheme = Scheme.test(buildAction: BuildAction.test(targets: [
            TargetReference(projectPath: path, name: appExtension.name),
            TargetReference(projectPath: path, name: app.name),
        ]))
        let project = Project.test(
            path: path,
            targets: [app, appExtension],
            schemes: [
                appScheme,
                extensionScheme,
            ]
        )

        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: app.name, path: project.path): [
                    .target(name: appExtension.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let (result, _) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject(targets: Array(project.targets.values)),
            graphTraverser: graphTraverser
        )

        // Then
        let schemeForExtension = result.map(\.xcScheme.wasCreatedForAppExtension)
        XCTAssertEqual(schemeForExtension, [
            nil, // Xcode omits the setting rather than have it set to `false`
            true,
        ])
    }

    func test_schemeGenerationLastUpgradeCheck_workspace() throws {
        // Given
        let target = Target.test()
        let project = Project.test(
            targets: [target],
            schemes: [.test()],
            lastUpgradeCheck: nil
        )
        let workspace = Workspace.test(
            projects: [project.path],
            schemes: [.test()],
            generationOptions: .test(lastXcodeUpgradeCheck: .init(13, 0, 0))
        )

        let graph = Graph.test(
            path: project.path,
            workspace: workspace,
            projects: [project.path: project],
            dependencies: [:]
        )
        let graphTraverser = GraphTraverser(graph: graph)
        let generatedProject = generatedProject(targets: Array(project.targets.values))

        // When
        let (result, _) = try subject.generateWorkspaceSchemes(
            workspace: workspace,
            generatedProjects: [generatedProject.path: generatedProject],
            graphTraverser: graphTraverser
        )

        XCTAssertEqual(
            result.first?.xcScheme.lastUpgradeVersion,
            "1300"
        )
    }

    func test_schemeGenerationLastUpgradeCheck_project() throws {
        // Given
        let target = Target.test()
        let project = Project.test(
            targets: [target],
            schemes: [.test()],
            lastUpgradeCheck: .init(13, 0, 0)
        )

        let graph = Graph.test(
            path: project.path,
            projects: [project.path: project],
            dependencies: [:]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let (result, _) = try subject.generateProjectSchemes(
            project: project,
            generatedProject: generatedProject(targets: Array(project.targets.values)),
            graphTraverser: graphTraverser
        )

        XCTAssertEqual(
            result.first?.xcScheme.lastUpgradeVersion,
            "1300"
        )
    }

    // MARK: - Helpers

    private func createGeneratedProjects(projects: [Project]) -> [AbsolutePath: GeneratedProject] {
        Dictionary(uniqueKeysWithValues: projects.map {
            (
                $0.xcodeProjPath,
                generatedProject(
                    targets: Array($0.targets.values),
                    projectPath: $0.xcodeProjPath.pathString
                )
            )
        })
    }

    private func generatedProject(targets: [Target], projectPath: String = "/Project.xcodeproj") -> GeneratedProject {
        var pbxTargets: [String: PBXTarget] = [:]
        targets.forEach { pbxTargets[$0.name] = PBXNativeTarget(name: $0.name) }
        let path = try! AbsolutePath(validating: projectPath)
        return GeneratedProject(pbxproj: .init(), path: path, targets: pbxTargets, name: path.basename)
    }

    func test_schemeTestAction_passes_through_swiftTestingOnly_parallelization() throws {
        // Given
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(targets: [target, testTarget])

        let testableTarget = TestableTarget(
            target: TargetReference(projectPath: project.path, name: "AppTests"),
            skipped: false,
            parallelization: .swiftTestingOnly,
            randomExecutionOrdering: false
        )
        let testAction = TestAction.test(targets: [testableTarget])
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: project.path, name: "App")])
        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)
        let graph = Graph.test(
            projects: [project.path: project],
            dependencies: [
                .target(name: testTarget.name, path: project.path): [
                    .target(name: target.name, path: project.path),
                ],
            ]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: project.path,
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then: the generated TestableReference preserves .swiftTestingOnly.
        // XcodeProj's serialiser turns that into an .xcscheme TestableReference without a
        // `parallelizable` attribute; that XML behaviour is covered separately by
        // XCSchemeMapperTests and TestPlanDescriptorTests.
        let result = try XCTUnwrap(got)
        let testableReference = try XCTUnwrap(result.testables.first)
        XCTAssertEqual(testableReference.parallelization, .swiftTestingOnly)
    }

    private func makeProfileActionScheme(
        _ launchArguments: Arguments? = nil,
        preActions: [ExecutionAction] = [],
        postActions: [ExecutionAction] = []
    ) -> Scheme {
        let projectPath = try! AbsolutePath(validating: "/somepath/Project")
        let appTargetReference = TargetReference(projectPath: projectPath, name: "App")
        let buildAction = BuildAction.test(targets: [appTargetReference])
        let testAction = TestAction.test(targets: [TestableTarget(target: appTargetReference)])
        let runAction = RunAction.test(configurationName: "Release", executable: appTargetReference, arguments: nil)
        let profileAction = ProfileAction.test(
            configurationName: "Beta Release",
            preActions: preActions,
            postActions: postActions,
            executable: appTargetReference,
            arguments: launchArguments
        )
        return Scheme.test(
            name: "App",
            buildAction: buildAction,
            testAction: testAction,
            runAction: runAction,
            profileAction: profileAction
        )
    }
}

@Suite(.coverageAttribution)
struct SchemeDescriptorsGeneratorDebuggerTests {
    private let subject = SchemeDescriptorsGenerator()

    @Test func schemeTestAction_withCustomLLDBInitFile() throws {
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Project")
        let lldbInitPath = projectPath.appending(components: "Derived", "TuistCacheDebugging", "test.lldbinit")
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: projectPath, targets: [testTarget])
        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            customLLDBInitFile: lldbInitPath
        )
        let scheme = Scheme.test(testAction: testAction)
        let generatedProject = GeneratedProject(
            pbxproj: .init(),
            path: project.xcodeProjPath,
            targets: [testTarget.name: PBXNativeTarget(name: testTarget.name)],
            name: project.xcodeProjPath.basename
        )

        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: GraphTraverser(graph: Graph.test(projects: [projectPath: project])),
            rootPath: projectPath,
            generatedProjects: [project.xcodeProjPath: generatedProject]
        )
        let result = try #require(got)

        #expect(result.customLLDBInitFile == "$(SRCROOT)/Derived/TuistCacheDebugging/test.lldbinit")
    }
}

@Suite(.coverageAttribution)
struct SchemeDescriptorsGeneratorCodeCoverageTests {
    private let subject = SchemeDescriptorsGenerator()

    @Test func schemeTestAction_with_codeCoverageTargets_fromLocalPackage() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let packagePath = try AbsolutePath(validating: "/somepath/Package")

        let target = Target.test(
            name: "App",
            product: .app,
            dependencies: [.package(product: "PackageProduct", type: .runtime)]
        )
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            coverage: true,
            codeCoverageTargets: [TargetReference(projectPath: packagePath, name: "PackageProduct")]
        )
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])

        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)

        let project = Project.test(
            path: projectPath,
            targets: [target, testTarget],
            packages: [.local(path: packagePath)]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try #require(got)
        #expect(result.onlyGenerateCoverageForSpecifiedTargets == true)
        let references = try #require(result.codeCoverageTargets)
        let reference = try #require(references.first)
        #expect(references.count == 1)
        #expect(reference.referencedContainer == "container:../Package")
        #expect(reference.blueprintIdentifier == "PackageProduct")
        #expect(reference.buildableName == "PackageProduct")
        #expect(reference.blueprintName == "PackageProduct")
        #expect(reference.buildableIdentifier == "primary")
    }

    @Test func schemeTestAction_with_codeCoverageTargets_notMatchingALocalPackageProduct() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")
        let packagePath = try AbsolutePath(validating: "/somepath/Package")

        let target = Target.test(
            name: "App",
            product: .app,
            dependencies: [.package(product: "PackageProduct", type: .runtime)]
        )
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            coverage: true,
            // The name of the package target backing the product, not the product itself.
            codeCoverageTargets: [TargetReference(projectPath: packagePath, name: "PackageProductCore")]
        )
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])

        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)

        let project = Project.test(
            path: projectPath,
            targets: [target, testTarget],
            packages: [.local(path: packagePath)]
        )
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try #require(got)
        let references = try #require(result.codeCoverageTargets)
        #expect(references.isEmpty)
        #expect(result.onlyGenerateCoverageForSpecifiedTargets == nil)
    }

    @Test func schemeTestAction_with_codeCoverageTargets_notInGraphNorPackages() throws {
        // Given
        let projectPath = try AbsolutePath(validating: "/somepath/Project")

        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)

        let testAction = TestAction.test(
            targets: [TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests"))],
            coverage: true,
            codeCoverageTargets: [
                TargetReference(
                    projectPath: try AbsolutePath(validating: "/somepath/Unknown"),
                    name: "UnknownTarget"
                ),
            ]
        )
        let buildAction = BuildAction.test(targets: [TargetReference(projectPath: projectPath, name: "App")])

        let scheme = Scheme.test(name: "AppTests", shared: true, buildAction: buildAction, testAction: testAction)

        let project = Project.test(path: projectPath, targets: [target, testTarget])
        let graph = Graph.test(
            projects: [project.path: project]
        )
        let graphTraverser = GraphTraverser(graph: graph)

        // When
        let got = try subject.schemeTestAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: createGeneratedProjects(projects: [project])
        )

        // Then
        let result = try #require(got)
        let references = try #require(result.codeCoverageTargets)
        #expect(references.isEmpty)
    }

    private func createGeneratedProjects(projects: [Project]) -> [AbsolutePath: GeneratedProject] {
        Dictionary(uniqueKeysWithValues: projects.map { project in
            var pbxTargets: [String: PBXTarget] = [:]
            for target in project.targets.values {
                pbxTargets[target.name] = PBXNativeTarget(name: target.name)
            }
            return (
                project.xcodeProjPath,
                GeneratedProject(
                    pbxproj: .init(),
                    path: project.xcodeProjPath,
                    targets: pbxTargets,
                    name: project.xcodeProjPath.basename
                )
            )
        })
    }
}

@Suite(.coverageAttribution)
struct SchemeDescriptorsGeneratorTestPlanTests {
    @Test func generates_test_plan_side_effects_only_for_generated_plans() throws {
        let projectPath = try AbsolutePath(validating: "/Project")
        let target = Target.test(name: "App", product: .app)
        let testTarget = Target.test(name: "AppTests", product: .unitTests)
        let planPath = projectPath.appending(component: "UnitTests.xctestplan")
        let plan = TestPlan(
            path: planPath,
            testTargets: [
                TestableTarget(target: TargetReference(projectPath: projectPath, name: "AppTests")),
            ],
            isDefault: true,
            kind: .generated,
            language: "en",
            region: "US"
        )
        let existingPlan = TestPlan(
            path: projectPath.appending(component: "Existing.xctestplan"),
            testTargets: [],
            isDefault: false,
            kind: .referenced
        )
        let scheme = Scheme.test(testAction: TestAction.test(testPlans: [plan, existingPlan]))
        let project = Project.test(path: projectPath, targets: [target, testTarget], schemes: [scheme])
        let graphTraverser = GraphTraverser(graph: .test(projects: [project.path: project]))
        let generatedProject = GeneratedProject(
            pbxproj: .init(),
            path: project.xcodeProjPath,
            targets: ["App": PBXNativeTarget(name: "App"), "AppTests": PBXNativeTarget(name: "AppTests")],
            name: project.xcodeProjPath.basename
        )

        let (_, sideEffects) = try SchemeDescriptorsGenerator().generateProjectSchemes(
            project: project,
            generatedProject: generatedProject,
            graphTraverser: graphTraverser
        )

        let testPlanDescriptors = sideEffects.compactMap { sideEffect -> TestPlanDescriptor? in
            guard case let .testPlan(descriptor) = sideEffect else { return nil }
            return descriptor
        }
        #expect(testPlanDescriptors.count == 1)
        let descriptor = try #require(testPlanDescriptors.first)
        #expect(descriptor.path == planPath)
        #expect(descriptor.testTargets.map(\.pbxTarget.name) == ["AppTests"])
        #expect(descriptor.language == "en")
        #expect(descriptor.region == "US")
    }
}

@Suite(.coverageAttribution)
struct SchemeDescriptorsGeneratorBuildForTests {
    @Test func perTargetBuildForOptions() throws {
        try expectBuildFor(
            options: [.analyzing, .archiving, .profiling, .running],
            expected: [.analyzing, .archiving, .profiling, .running]
        )
    }

    @Test func explicitlyEmptyBuildForOptions() throws {
        try expectBuildFor(options: [], expected: [])
    }

    @Test func defaultBuildForOptions() throws {
        try expectBuildFor(options: nil, expected: [.analyzing, .archiving, .profiling, .running, .testing])
    }

    private func expectBuildFor(
        options: Set<BuildAction.BuildFor>?,
        expected: [XCScheme.BuildAction.Entry.BuildFor]
    ) throws {
        let projectPath = try AbsolutePath(validating: "/somepath/Workspace/Projects/Project")
        let xcodeProjPath = projectPath.appending(component: "Project.xcodeproj")
        let appReference = TargetReference(projectPath: projectPath, name: "App")
        let testsReference = TargetReference(projectPath: projectPath, name: "AppTests")
        var buildAction = BuildAction(
            targets: [appReference, testsReference],
            buildFor: [testsReference: [.testing]]
        )
        buildAction.buildFor[appReference] = options
        let scheme = Scheme.test(buildAction: buildAction)
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let project = Project.test(path: projectPath, xcodeProjPath: xcodeProjPath, targets: [app, tests])
        let graphTraverser = GraphTraverser(graph: .test(projects: [project.path: project]))
        let generatedProject = GeneratedProject(
            pbxproj: .init(),
            path: xcodeProjPath,
            targets: ["App": PBXNativeTarget(name: "App"), "AppTests": PBXNativeTarget(name: "AppTests")],
            name: "Project"
        )

        let got = try SchemeDescriptorsGenerator().schemeBuildAction(
            scheme: scheme,
            graphTraverser: graphTraverser,
            rootPath: try AbsolutePath(validating: "/somepath/Workspace"),
            generatedProjects: [xcodeProjPath: generatedProject]
        )

        let result = try #require(got)
        #expect(result.buildActionEntries.count == 2)
        #expect(result.buildActionEntries[0].buildFor == expected)
        #expect(result.buildActionEntries[1].buildFor == [.testing])
    }
}

@Suite(.coverageAttribution)
struct GeneratedTestPlanCoverageSchemeTests {
    @Test(arguments: [false, true])
    func coverage_resolves_actual_targets_and_rejects_unavailable_projects(external: Bool) throws {
        let root = try AbsolutePath(validating: "/Project")
        let otherPath = root.appending(component: "Framework")
        let app = Target.test(name: "App", product: .app)
        let tests = Target.test(name: "AppTests", product: .unitTests)
        let framework = Target.test(name: "Framework", product: .framework)
        let coverageReference = TargetReference(projectPath: external ? otherPath : root, name: external ? "Framework" : "App")
        let plan = TestPlan(
            path: root.appending(component: "Plan.xctestplan"),
            testTargets: [.init(target: .init(projectPath: root, name: "AppTests"))],
            isDefault: true,
            kind: .generated,
            coverage: true,
            codeCoverageTargets: [coverageReference],
            language: "fr",
            region: "NZ"
        )
        let scheme = Scheme(name: "Scheme", testAction: .test(testPlans: [plan]))
        let project = Project.test(
            path: root, xcodeProjPath: root.appending(component: "App.xcodeproj"), targets: [app, tests], schemes: [scheme]
        )
        let otherProject = Project.test(
            path: otherPath, xcodeProjPath: otherPath.appending(component: "Framework.xcodeproj"), targets: [framework]
        )
        let workspace = Workspace.test(
            path: root,
            xcWorkspacePath: root.appending(component: "App.xcworkspace"),
            projects: [root, otherPath],
            schemes: [scheme]
        )
        let traverser = GraphTraverser(graph: .test(
            path: root, workspace: workspace, projects: [root: project, otherPath: otherProject]
        ))
        let appPBX = PBXNativeTarget(name: "App")
        let frameworkPBX = PBXNativeTarget(name: "Framework")
        let generated = GeneratedProject.test(
            path: project.xcodeProjPath,
            targets: ["App": appPBX, "AppTests": PBXNativeTarget(name: "AppTests")]
        )
        let generator = SchemeDescriptorsGenerator()
        if external {
            #expect(throws: SchemeDescriptorsGeneratorError.unresolvedTestPlanCoverageTarget(
                plan: plan.path, target: coverageReference
            )) {
                try generator.generateProjectSchemes(project: project, generatedProject: generated, graphTraverser: traverser)
            }
        } else {
            let (_, effects) = try generator.generateProjectSchemes(
                project: project, generatedProject: generated, graphTraverser: traverser
            )
            #expect(effects.count == 1)
        }

        let (_, effects) = try generator.generateWorkspaceSchemes(
            workspace: workspace,
            generatedProjects: [
                project.xcodeProjPath: generated,
                otherProject.xcodeProjPath: .test(path: otherProject.xcodeProjPath, targets: ["Framework": frameworkPBX]),
            ],
            graphTraverser: traverser
        )
        let descriptor = try #require(effects.compactMap { effect -> TestPlanDescriptor? in
            guard case let .testPlan(descriptor) = effect else { return nil }
            return descriptor
        }.first)
        let json = try #require(JSONSerialization.jsonObject(with: descriptor.encode()) as? [String: Any])
        let options = try #require(json["defaultOptions"] as? [String: Any])
        #expect(options["language"] as? String == "fr")
        #expect(options["region"] as? String == "NZ")
        let coverage = try #require(options["codeCoverage"] as? [String: Any])
        let targets = try #require(coverage["targets"] as? [[String: String]])
        let expectedProject = external ? otherProject : project
        #expect(targets == [[
            "name": external ? "Framework" : "App",
            "identifier": external ? frameworkPBX.uuid : appPBX.uuid,
            "containerPath": "container:\(expectedProject.xcodeProjPath.relative(to: root).pathString)",
        ]])
    }
}
