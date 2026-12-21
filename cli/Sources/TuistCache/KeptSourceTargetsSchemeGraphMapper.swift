import TuistCore
import XcodeGraph

/// Stops schemes from building kept source targets for testing.
///
/// With `keepSourceTargets`, binary cache replacement leaves each replaced target in its project as a source target
/// tagged `tuist:binary-sources`, while its consumers link the cached binary. Schemes created before that replacement
/// (project schemes, and the workspace scheme of test automation) still build those targets. A test build then compiles
/// the kept source target and also processes the cached XCFramework its consumers link, and both write the same
/// product into the products directory ("Multiple commands produce").
///
/// Testing already builds whatever the test targets depend on, so kept source targets lose only the testing purpose.
/// Their other purposes stay, so building a scheme still compiles their sources.
public struct KeptSourceTargetsSchemeGraphMapper: GraphMapping {
    public init() {}

    public func map(
        graph: Graph,
        environment: MapperEnvironment
    ) async throws -> (Graph, [SideEffectDescriptor], MapperEnvironment) { // swiftlint:disable:this large_tuple
        let keptSourceTargets = Set(graph.projects.flatMap { path, project in
            project.targets.values
                .filter { $0.metadata.tags.contains("tuist:binary-sources") }
                .map { TargetReference(projectPath: path, name: $0.name) }
        })
        guard !keptSourceTargets.isEmpty else { return (graph, [], environment) }

        func excludingTesting(_ schemes: [Scheme]) -> [Scheme] {
            schemes.map { scheme in
                var scheme = scheme
                guard var buildAction = scheme.buildAction else { return scheme }
                for target in buildAction.targets where keptSourceTargets.contains(target) {
                    let purposes = buildAction.buildFor[target] ?? Set(BuildAction.BuildFor.allCases)
                    buildAction.buildFor[target] = purposes.subtracting([.testing])
                }
                scheme.buildAction = buildAction
                return scheme
            }
        }

        var graph = graph
        graph.projects = graph.projects.mapValues { project in
            var project = project
            project.schemes = excludingTesting(project.schemes)
            return project
        }
        graph.workspace.schemes = excludingTesting(graph.workspace.schemes)
        return (graph, [], environment)
    }
}
