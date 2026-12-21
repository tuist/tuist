import Path
import Testing
import TuistCore
import XcodeGraph

import TestCoverageAttribution
@testable import TuistCache

@Suite(.coverageAttribution)
struct KeptSourceTargetsSchemeGraphMapperTests {
    private let subject = KeptSourceTargetsSchemeGraphMapper()
    private let projectPath: AbsolutePath = "/Core"
    private let otherProjectPath: AbsolutePath = "/Feature"
    private var core: TargetReference { TargetReference(projectPath: projectPath, name: "Core") }
    private var coreTests: TargetReference { TargetReference(projectPath: projectPath, name: "CoreTests") }

    @Test func excludesKeptSourceTargetsFromTestingInModuleSchemes() async throws {
        let graph = graph(
            coreIsKeptSource: true,
            schemes: [
                .test(
                    name: "Core",
                    buildAction: BuildAction(targets: [core]),
                    testAction: .test(targets: [TestableTarget(target: coreTests)])
                ),
            ]
        )

        let (got, sideEffects, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let buildAction = try #require(got.projects[projectPath]?.schemes.first?.buildAction)
        #expect(buildAction.targets == [core])
        #expect(buildAction.buildFor[core] == [.analyzing, .archiving, .profiling, .running])
        #expect(sideEffects.isEmpty)
    }

    @Test func leavesOtherTargetsInTheSchemeUntouched() async throws {
        let graph = graph(
            coreIsKeptSource: true,
            schemes: [.test(name: "Core", buildAction: BuildAction(targets: [core, coreTests]))]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let buildAction = try #require(got.projects[projectPath]?.schemes.first?.buildAction)
        #expect(buildAction.buildFor[core] == [.analyzing, .archiving, .profiling, .running])
        #expect(buildAction.buildFor[coreTests] == nil)
    }

    @Test func keepsExplicitPurposesOtherThanTesting() async throws {
        let graph = graph(
            coreIsKeptSource: true,
            schemes: [
                .test(name: "Core", buildAction: BuildAction(targets: [core], buildFor: [core: [.running, .testing]])),
            ]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(got.projects[projectPath]?.schemes.first?.buildAction?.buildFor[core] == [.running])
    }

    @Test func excludesKeptSourceTargetsOfOtherProjects() async throws {
        let feature = TargetReference(projectPath: otherProjectPath, name: "Feature")
        var graph = graph(coreIsKeptSource: true, schemes: [])
        graph.projects[otherProjectPath] = Project.test(
            path: otherProjectPath,
            name: "Feature",
            targets: [.test(name: "Feature", product: .staticFramework)],
            schemes: [.test(name: "Feature", buildAction: BuildAction(targets: [feature, core]))]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let buildAction = try #require(got.projects[otherProjectPath]?.schemes.first?.buildAction)
        #expect(buildAction.buildFor[core] == [.analyzing, .archiving, .profiling, .running])
        #expect(buildAction.buildFor[feature] == nil)
    }

    @Test func excludesKeptSourceTargetsFromTestingInWorkspaceSchemes() async throws {
        var graph = graph(coreIsKeptSource: true, schemes: [])
        graph.workspace.schemes = [
            .test(
                name: "Workspace-Workspace",
                buildAction: BuildAction(targets: [core, coreTests]),
                testAction: .test(targets: [TestableTarget(target: coreTests)])
            ),
        ]

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let buildAction = try #require(got.workspace.schemes.first?.buildAction)
        #expect(buildAction.buildFor[core] == [.analyzing, .archiving, .profiling, .running])
        #expect(buildAction.buildFor[coreTests] == nil)
    }

    @Test func leavesGraphsWithoutKeptSourceTargetsUnchanged() async throws {
        let graph = graph(
            coreIsKeptSource: false,
            schemes: [
                .test(
                    name: "Core",
                    buildAction: BuildAction(targets: [core]),
                    testAction: .test(targets: [TestableTarget(target: coreTests)])
                ),
            ]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(got == graph)
    }

    private func graph(coreIsKeptSource: Bool, schemes: [Scheme]) -> Graph {
        let core = Target.test(
            name: "Core",
            product: .staticFramework,
            metadata: .metadata(tags: coreIsKeptSource ? ["tuist:binary-sources"] : [])
        )
        let coreTests = Target.test(name: "CoreTests", product: .unitTests)
        let project = Project.test(path: projectPath, name: "Core", targets: [core, coreTests], schemes: schemes)
        return Graph.test(
            workspace: .test(projects: [projectPath]),
            projects: [projectPath: project]
        )
    }
}
