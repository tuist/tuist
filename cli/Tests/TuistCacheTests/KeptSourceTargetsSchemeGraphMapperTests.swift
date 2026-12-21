import Path
import Testing
import TuistCore
import TuistSupport
import XcodeGraph

import TestCoverageAttribution
@testable import TuistCache

@Suite(.coverageAttribution)
struct KeptSourceTargetsSchemeGraphMapperTests {
    private let subject = KeptSourceTargetsSchemeGraphMapper()
    private let projectPath: AbsolutePath = "/Module"
    private let otherProjectPath: AbsolutePath = "/Core"

    @Test func excludesKeptSourceTargetsFromTestingOnly() async throws {
        let module = TargetReference(projectPath: projectPath, name: "Module")
        let tests = TargetReference(projectPath: projectPath, name: "ModuleTests")
        let graph = graph(
            moduleIsKeptSource: true,
            schemes: [.test(name: "Module", buildAction: BuildAction(targets: [module, tests]))]
        )

        let (got, sideEffects, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        let buildAction = try #require(got.projects[projectPath]?.schemes.first?.buildAction)
        #expect(buildAction.targets == [module, tests])
        #expect(buildAction.buildFor[module] == [.analyzing, .archiving, .profiling, .running])
        #expect(buildAction.buildFor[tests] == nil)
        #expect(sideEffects.isEmpty)
    }

    @Test func keepsExplicitPurposesOtherThanTesting() async throws {
        let module = TargetReference(projectPath: projectPath, name: "Module")
        let graph = graph(
            moduleIsKeptSource: true,
            schemes: [
                .test(
                    name: "Module",
                    buildAction: BuildAction(targets: [module], buildFor: [module: [.running, .testing]])
                ),
            ]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(got.projects[projectPath]?.schemes.first?.buildAction?.buildFor[module] == [.running])
    }

    @Test func excludesKeptSourceTargetsFromOtherProjects() async throws {
        let core = TargetReference(projectPath: otherProjectPath, name: "Core")
        let coreProject = Project.test(
            path: otherProjectPath,
            name: "Core",
            targets: [.test(name: "Core", product: .staticFramework, metadata: .metadata(tags: ["tuist:binary-sources"]))]
        )
        var graph = graph(
            moduleIsKeptSource: false,
            schemes: [.test(name: "Module", buildAction: BuildAction(targets: [core]))]
        )
        graph.projects[otherProjectPath] = coreProject

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(
            got.projects[projectPath]?.schemes.first?.buildAction?.buildFor[core]
                == [.analyzing, .archiving, .profiling, .running]
        )
    }

    @Test func leavesGraphsWithoutKeptSourceTargetsUnchanged() async throws {
        let module = TargetReference(projectPath: projectPath, name: "Module")
        let graph = graph(
            moduleIsKeptSource: false,
            schemes: [.test(name: "Module", buildAction: BuildAction(targets: [module]))]
        )

        let (got, _, _) = try await subject.map(graph: graph, environment: MapperEnvironment())

        #expect(got == graph)
    }

    private func graph(moduleIsKeptSource: Bool, schemes: [Scheme]) -> Graph {
        let module = Target.test(
            name: "Module",
            product: .staticFramework,
            metadata: .metadata(tags: moduleIsKeptSource ? ["tuist:binary-sources"] : [])
        )
        let tests = Target.test(name: "ModuleTests", product: .unitTests)
        let project = Project.test(path: projectPath, name: "Module", targets: [module, tests], schemes: schemes)
        return Graph.test(projects: [projectPath: project])
    }
}
