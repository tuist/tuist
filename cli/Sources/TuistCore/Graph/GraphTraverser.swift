import Foundation
import Path
import TuistLogging
import TuistSupport
import TuistThreadSafe
import XcodeGraph

import func TSCBasic.transitiveClosure

// swiftlint:disable type_body_length
public class GraphTraverser: GraphTraversing {
    public var name: String { graph.name }
    public var hasPackages: Bool { !graph.packages.flatMap(\.value).isEmpty }
    public var path: Path.AbsolutePath { graph.path }
    public var workspace: Workspace { graph.workspace }
    public var projects: [Path.AbsolutePath: Project] { graph.projects }

    /// It returns the targets of the graph projects.
    /// - Returns: A dictionary where the key is the path to the project, and the value are a dictionary where
    ///            the keys are the name of the targets, and the value the target representation.
    public func targets() -> [Path.AbsolutePath: [String: Target]] {
        return projects.mapValues { $0.targets }
    }

    public var dependencies: [GraphDependency: Set<GraphDependency>] { graph.dependencies }

    private let graph: Graph
    private let conditionCache = ShardedGraphCache<PlatformCondition.CombinationResult>()
    private let conditionIndexCache = ThreadSafe<ConditionIndex?>(nil)
    private let precompiledSwiftMacroExecutablesCache = GraphCache<GraphDependency, Set<String>>()
    private let precompiledDynamicLibrariesAndFrameworksCache = GraphCache<GraphDependency, [GraphDependency]>()
    private let linkableDependenciesCache = GraphCache<LinkableDependenciesKey, Set<GraphDependencyReference>>()
    private let searchablePathDependenciesCache = GraphCache<GraphDependency, Set<GraphDependencyReference>>()
    private let resourceBundleGraphDependenciesCache = GraphCache<GraphDependency, Set<GraphDependency>>()
    private let localResourceBundlesCache = GraphCache<Int, DenseIndexSet>()
    private let externalOrPrecompiledResourceBundlesCache = GraphCache<Int, DenseIndexSet>()
    private let librariesAndXCFrameworksCache = GraphCache<Int, DenseIndexSet>()
    private let librarySearchPathsCache = GraphCache<Int, LibrarySearchPaths>()
    private let precompiledMacroDependenciesCache = GraphCache<Int, DenseIndexSet>()
    private let transitiveStaticDependenciesCache = GraphCache<Int, DenseIndexSet>()
    private let staticSwiftXCFrameworksBehindDynamicXCFrameworksCache = GraphCache<GraphDependency, Set<GraphDependency>>()
    private let embeddableFrameworksCache = GraphCache<GraphDependency, Set<GraphDependencyReference>>()
    private let staticXCFrameworksBehindXCFrameworkCache = GraphCache<GraphDependency, Set<GraphDependency>>()
    private let staticObjcXCFrameworksBehindXCFrameworkCache = GraphCache<GraphDependency, Set<GraphDependency>>()
    private let staticObjcXCFrameworksReachableViaCachedTargetsCache =
        GraphCache<GraphDependency, Set<GraphDependency>>()
    private let staticSwiftXCFrameworksReachableViaCachedTargetsCache =
        GraphCache<GraphDependency, Set<GraphDependency>>()
    private let packageProductsToBuildCache =
        GraphCache<GraphDependency, [GraphDependency: PlatformCondition.CombinationResult]>()
    private let packageProductsToLinkCache =
        GraphCache<GraphDependency, [GraphDependency: PlatformCondition.CombinationResult]>()

    struct LinkableDependenciesKey: Hashable {
        let target: GraphDependency
        let shouldExcludeHostAppDependencies: Bool
    }

    private let systemFrameworkMetadataProvider: SystemFrameworkMetadataProviding =
        SystemFrameworkMetadataProvider()
    private let targetDirectTargetDependenciesCache: ThreadSafe<[GraphTarget: [GraphTarget]]> =
        ThreadSafe([:])
    private let dependentsByDependencyCache = ThreadSafe<[GraphDependency: [GraphDependency]]?>(nil)
    private let dependencyIndexCache = ThreadSafe<DependencyIndex?>(nil)

    public required init(graph: Graph) {
        self.graph = graph
    }

    private static func computeConditionalTargets(graph: Graph) -> Set<GraphDependency> {
        if graph.dependencyConditions.isEmpty {
            return []
        }
        let directConditionalTargets = Set(graph.dependencyConditions.keys.map { [$0.from, $0.to] }.joined())
        var stack = Array(directConditionalTargets)
        var visited = Set<GraphDependency>()
        var references = Set<GraphDependency>()
        while let node = stack.popLast() {
            if visited.contains(node) {
                continue
            }
            visited.insert(node)
            if !directConditionalTargets.contains(node) {
                references.insert(node)
            }
            if let deps = graph.dependencies[node] {
                for dep in deps where !visited.contains(dep) {
                    stack.append(dep)
                }
            }
        }
        return references.union(directConditionalTargets)
    }

    public var hasRemotePackages: Bool {
        graph.packages.values.flatMap(\.values).first(where: {
            switch $0 {
            case .remote: return true
            case .local: return false
            }
        }) != nil
    }

    public func rootTargets() -> Set<GraphTarget> {
        Set(
            graph.workspace.projects.reduce(into: Set()) { result, path in
                result.formUnion(targets(at: path))
            }
        )
    }

    public func allTargets() -> Set<GraphTarget> {
        allTargets(excludingExternalTargets: false)
    }

    public func allTargetsTopologicalSorted() throws -> [GraphTarget] {
        try topologicalSort(
            Array(allTargets()),
            successors: {
                directTargetDependencies(path: $0.path, name: $0.target.name).map(\.graphTarget)
            }
        ).reversed()
    }

    public func allInternalTargets() -> Set<GraphTarget> {
        allTargets(excludingExternalTargets: true)
    }

    public func allTestPlans() -> Set<TestPlan> {
        Set(schemes().flatMap { $0.testAction?.testPlans ?? [] })
    }

    public func rootProjects() -> Set<Project> {
        Set(
            graph.workspace.projects.compactMap {
                projects[$0]
            }
        )
    }

    public func schemes() -> [Scheme] {
        projects.values.flatMap(\.schemes) + graph.workspace.schemes
    }

    public func testTargets(for schemeName: String) -> Set<GraphTarget> {
        guard let scheme = schemes().first(where: { $0.name == schemeName }),
              let testAction = scheme.testAction
        else { return Set() }
        var testTargetRefSet = Set(testAction.targets.map(\.target))
        if let testPlans = testAction.testPlans {
            testTargetRefSet.formUnion(testPlans.flatMap(\.testTargets).map(\.target))
        }
        return allTargets().filter { graphTarget in
            testTargetRefSet.contains(
                TargetReference(projectPath: graphTarget.path, name: graphTarget.target.name)
            )
        }
    }

    public func precompiledFrameworksPaths() -> Set<Path.AbsolutePath> {
        let dependencies = graph.dependencies.reduce(into: Set<GraphDependency>()) { acc, next in
            acc.formUnion([next.key])
            acc.formUnion(next.value)
        }
        return Set(
            dependencies.compactMap { dependency -> Path.AbsolutePath? in
                guard case let GraphDependency.framework(path, _, _, _, _, _, _) = dependency else {
                    return nil
                }
                return path
            }
        )
    }

    public func targets(product: Product) -> Set<GraphTarget> {
        var filteredTargets: Set<GraphTarget> = Set()
        for (path, projectTargets) in targets() {
            for target in projectTargets.values {
                guard target.product == product else { continue }
                guard let project = projects[path] else { continue }
                filteredTargets.formUnion([
                    GraphTarget(path: path, target: target, project: project),
                ])
            }
        }
        return filteredTargets
    }

    public func target(path: Path.AbsolutePath, name: String) -> GraphTarget? {
        guard let project = graph.projects[path],
              let target = project.targets[name]
        else { return nil }
        return GraphTarget(path: path, target: target, project: project)
    }

    public func targets(at path: Path.AbsolutePath) -> Set<GraphTarget> {
        guard let project = graph.projects[path] else { return Set() }
        return Set(
            project.targets.values.map { GraphTarget(path: path, target: $0, project: project) }
        )
    }

    public func testPlan(name: String) -> TestPlan? {
        allTestPlans().first { $0.name == name }
    }

    public func allTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphTarget> {
        guard let target = target(path: path, name: name) else { return [] }
        return allTargetDependencies(traversingFromTargets: [target])
    }

    public func allTargetDependencies(traversingFromTargets: [GraphTarget]) -> Set<GraphTarget> {
        return transitiveClosure(traversingFromTargets) { target in
            if let cachedTargetDependencies = targetDirectTargetDependenciesCache.value[target] {
                return cachedTargetDependencies
            } else {
                let values = Array(
                    directTargetDependencies(
                        path: target.path,
                        name: target.target.name
                    )
                )
                .map(\.graphTarget)
                targetDirectTargetDependenciesCache.mutate { cache in
                    cache[target] = values
                }
                return values
            }
        }
    }

    /// Collects App Intents metadata directories from transitive static XCFramework dependencies.
    ///
    /// This is intentionally limited to static XCFrameworks. Dynamic frameworks already expose their
    /// App Intents metadata through the normal framework bundle layout that Xcode consumes as part of
    /// its regular dependency metadata handling. The cached static XCFramework case is different: Tuist
    /// needs to discover those metadata directories so project generation can recreate the sibling
    /// `<Name>.appintents` layout and populate the dependency metadata file lists before Xcode processes
    /// App Intents for the runnable target.
    public func staticXCFrameworkAppIntentsMetadata(
        path: AbsolutePath,
        name: String
    ) throws -> Set<StaticXCFrameworkAppIntentsMetadata> {
        var queue = Array(graph.dependencies[.target(name: name, path: path), default: []])
        var visited: Set<GraphDependency> = []
        var result: Set<StaticXCFrameworkAppIntentsMetadata> = []

        while let dependency = queue.popLast() {
            guard visited.insert(dependency).inserted else { continue }

            if case let .xcframework(xcframework) = dependency, xcframework.linking == .static {
                for library in xcframework.infoPlist.libraries where library.path.extension == "framework" {
                    let metadataPath = xcframework.path
                        .appending(component: library.identifier)
                        .appending(try RelativePath(validating: library.path.pathString))
                        .appending(component: "Metadata.appintents")
                    result.insert(.init(frameworkName: library.binaryName, metadataPath: metadataPath))
                }
            }

            queue.append(contentsOf: graph.dependencies[dependency, default: []])
        }

        return result
    }

    public func directTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        let target = GraphDependency.target(name: name, path: path)
        guard let dependencies = graph.dependencies[target]
        else { return [] }
        let targetDependencies =
            dependencies
                .compactMap(\.targetDependency)

        return Set(convertToGraphTargetReferences(targetDependencies, for: target))
    }

    public func directLocalTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        let target = GraphDependency.target(name: name, path: path)
        guard let dependencies = graph.dependencies[target],
              graph.projects[path] != nil
        else { return [] }

        let localTargetDependencies =
            dependencies
                .compactMap(\.targetDependency)
                .filter { $0.path == path }

        return Set(convertToGraphTargetReferences(localTargetDependencies, for: target))
    }

    public func directNonExternalTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        directTargetDependencies(path: path, name: name)
            .filter { reference in
                switch reference.graphTarget.project.type {
                case .local:
                    return true
                case .external:
                    return false
                }
            }
    }

    /// Returns all direct target dependencies where the target is in another project.
    private func directNonLocalTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphTargetReference> {
        let dependencies = directTargetDependencies(path: path, name: name)
        return dependencies.subtracting(directLocalTargetDependencies(path: path, name: name))
    }

    func convertToGraphTargetReferences(
        _ dependencies: [(name: String, path: Path.AbsolutePath)],
        for target: GraphDependency
    ) -> [GraphTargetReference] {
        dependencies.compactMap { dependencyName, dependencyPath -> GraphTargetReference? in
            guard let projectDependencies = graph.projects[dependencyPath]?.targets,
                  let dependencyTarget = projectDependencies[dependencyName],
                  let dependencyProject = graph.projects[dependencyPath]
            else {
                return nil
            }
            let condition = graph.dependencyConditions[
                (target, .target(name: dependencyTarget.name, path: dependencyPath))
            ]
            let graphTarget = GraphTarget(
                path: dependencyPath, target: dependencyTarget, project: dependencyProject
            )
            return GraphTargetReference(target: graphTarget, condition: condition)
        }
    }

    private func executableNonLocalDependencies(path: Path.AbsolutePath, targetName: String) -> Set<GraphDependencyReference> {
        let dependencies = directNonLocalTargetDependencies(path: path, name: targetName)
            .filter {
                [.app, .appExtension].contains($0.target.product)
            }
            .map { GraphDependencyReference.product(target: $0.target.name, productName: $0.target.productNameWithExtension) }

        return Set(dependencies)
    }

    public func resourceBundleDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphDependencyReference
    > {
        let rootDependency = GraphDependency.target(name: name, path: path)
        return Set(
            resourceBundleGraphDependencies(path: path, name: name)
                .compactMap { dependencyReference(to: $0, from: rootDependency) }
        )
    }

    public func resourceBundleTargetDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphTargetReference> {
        let rootDependency = GraphDependency.target(name: name, path: path)
        return Set(resourceBundleGraphDependencies(path: path, name: name).compactMap { dependency in
            guard let graphTarget = target(from: dependency),
                  case let .condition(condition) = combinedCondition(to: dependency, from: rootDependency)
            else { return nil }
            return GraphTargetReference(target: graphTarget, condition: condition)
        })
    }

    private func resourceBundleGraphDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphDependency> {
        let cacheKey = GraphDependency.target(name: name, path: path)
        if let cached = resourceBundleGraphDependenciesCache[cacheKey] {
            return cached
        }
        let bundles = uncachedResourceBundleGraphDependencies(path: path, name: name)
        resourceBundleGraphDependenciesCache[cacheKey] = bundles
        return bundles
    }

    private func uncachedResourceBundleGraphDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphDependency> {
        guard let target = graph.projects[path]?.targets[name] else { return [] }

        func canHostResources(target: Target) -> Bool {
            target.supportsResources && target.product != .staticFramework
        }

        guard canHostResources(target: target) else { return [] }

        func canHostResources(dependency: GraphDependency) -> Bool {
            testTarget(dependency: dependency) { canHostResources(target: $0) }
        }

        let rootDependency = GraphDependency.target(name: name, path: path)
        let embedsPlugins = target.canEmbedPlugins()
        let bundles = reachableDependencies(
            from: rootDependency,
            cache: localResourceBundlesCache,
            test: { dependency in
                isDependencyResourceBundle(dependency: dependency) &&
                    !(isDependencyExternal(dependency) || dependency.isPrecompiled)
            },
            skip: canHostResources
        )
        .filter { !(embedsPlugins && canDependencyEmbedAsPlugin(dependency: $0)) }

        // External bundles are copied only to targets that can embed products to follow SPM logic.
        // This prevents scenarios when a bundle is copied to a dynamic framework and the SPM targets then can't find it.
        // See this issue for more detalis: https://github.com/tuist/tuist/pull/6565
        // Precompiled bundles are embedded to any downstream target that supports resources to ensure Xcode previews work
        // reliably.
        // See this issue for more details: https://github.com/tuist/tuist/pull/6865
        let embedsExternalBundles = canEmbedBundles(target: target)
        let externalBundles = reachableDependencies(
            from: rootDependency,
            cache: externalOrPrecompiledResourceBundlesCache,
            test: { dependency in
                isDependencyResourceBundle(dependency: dependency) &&
                    (dependency.isPrecompiled || isDependencyExternal(dependency))
            },
            skip: canDependencyEmbedBundles
        )
        .filter { $0.isPrecompiled || embedsExternalBundles }

        return bundles.union(externalBundles)
    }

    /// Every dependency in the graph numbered densely, with each one's children by number, so that walks memoizing what
    /// they select below every dependency can store a `DenseIndexSet` per dependency.
    private struct DependencyIndex {
        let dependencies: [GraphDependency]
        let numbers: [GraphDependency: Int]
        let children: [[Int]]
    }

    private func dependencyIndex() -> DependencyIndex {
        dependencyIndexCache.mutate { cache in
            if let cache { return cache }
            var dependencies: [GraphDependency] = []
            var numbers: [GraphDependency: Int] = [:]
            var children: [[Int]] = []
            func number(of dependency: GraphDependency) -> Int {
                if let number = numbers[dependency] { return number }
                numbers[dependency] = dependencies.count
                dependencies.append(dependency)
                children.append([])
                return dependencies.count - 1
            }
            for (dependency, dependencyChildren) in graph.dependencies {
                let parent = number(of: dependency)
                let childNumbers = dependencyChildren.map(number(of:))
                children[parent] = childNumbers
            }
            let index = DependencyIndex(dependencies: dependencies, numbers: numbers, children: children)
            cache = index
            return index
        }
    }

    /// Returns what `filterDependencies(from:test:skip:)` returns for `rootDependency`, memoizing what the walk selects
    /// below every dependency it goes through in `cache`.
    ///
    /// Walking every target's whole subgraph separately is quadratic on deep graphs, while what a walk selects below a
    /// dependency does not depend on where the walk started. `test` and `skip` must therefore not depend on the root, and
    /// every call that shares a `cache` must pass the same ones. On a cycle through a skipped dependency, what is selected
    /// below a dependency can include the dependency itself; like `filterDependencies`, the result leaves out the root.
    /// When the walk itself runs into a cycle, it falls back to `filterDependencies(from:test:skip:)`.
    private func reachableDependencies(
        from rootDependency: GraphDependency,
        cache: GraphCache<Int, DenseIndexSet>,
        test: (GraphDependency) -> Bool,
        skip: (GraphDependency) -> Bool
    ) -> Set<GraphDependency> {
        let index = dependencyIndex()
        var dependencies = Set<GraphDependency>()
        for number in reachableDependencyNumbers(from: rootDependency, index: index, cache: cache, test: test, skip: skip) {
            dependencies.insert(index.dependencies[number])
        }
        return dependencies
    }

    /// `reachableDependencies(from:cache:test:skip:)` as numbers in `index`.
    private func reachableDependencyNumbers(
        from rootDependency: GraphDependency,
        index: DependencyIndex,
        cache: GraphCache<Int, DenseIndexSet>,
        test: (GraphDependency) -> Bool,
        skip: (GraphDependency) -> Bool
    ) -> DenseIndexSet {
        guard let root = index.numbers[rootDependency] else { return DenseIndexSet() }

        func result(_ selected: DenseIndexSet) -> DenseIndexSet {
            var selected = selected
            selected.remove(root)
            return selected
        }

        if let cached = cache[root] { return result(cached) }

        struct Frame {
            let dependency: Int
            var nextChildIndex = 0
            var selected = DenseIndexSet()
        }

        var inProgress = DenseIndexSet()
        inProgress.insert(root)
        var stack = [Frame(dependency: root)]
        while let frame = stack.last {
            let frameIndex = stack.count - 1
            let children = index.children[frame.dependency]
            guard frame.nextChildIndex < children.count else {
                let completed = stack.removeLast()
                inProgress.remove(completed.dependency)
                cache[completed.dependency] = completed.selected
                guard let parentIndex = stack.indices.last else { return result(completed.selected) }
                stack[parentIndex].selected.formUnion(completed.selected)
                continue
            }

            let child = children[frame.nextChildIndex]
            if inProgress.contains(child) {
                var selected = DenseIndexSet()
                // Everything `filterDependencies` reaches is in the graph's dependencies, so it is numbered.
                for dependency in filterDependencies(from: rootDependency, test: test, skip: skip) {
                    selected.insert(index.numbers[dependency]!)
                }
                return selected
            }
            stack[frameIndex].nextChildIndex += 1
            let childDependency = index.dependencies[child]
            if test(childDependency) {
                stack[frameIndex].selected.insert(child)
            }
            guard !skip(childDependency) else { continue }
            if let cached = cache[child] {
                stack[frameIndex].selected.formUnion(cached)
            } else {
                inProgress.insert(child)
                stack.append(Frame(dependency: child))
            }
        }
        return DenseIndexSet()
    }

    public func target(from dependency: GraphDependency) -> GraphTarget? {
        guard case let GraphDependency.target(name, path, _) = dependency else { return nil }
        return target(path: path, name: name)
    }

    public func appExtensionDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        let validProducts: [Product] = [
            .appExtension, .stickerPackExtension, .watch2Extension, .tvTopShelfExtension,
            .messagesExtension,
        ]
        return Set(
            directTargetDependencies(path: path, name: name)
                .filter { validProducts.contains($0.target.product) }
        )
    }

    public func extensionKitExtensionDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        let validProducts: [Product] = [
            .extensionKitExtension,
        ]
        return Set(
            directLocalTargetDependencies(path: path, name: name)
                .filter { validProducts.contains($0.target.product) }
        )
    }

    public func loginItemDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphTargetReference> {
        Set(
            directLocalTargetDependencies(path: path, name: name)
                .filter { $0.target.product == .loginItem }
        )
    }

    public func appClipDependencies(path: Path.AbsolutePath, name: String) -> GraphTargetReference? {
        directLocalTargetDependencies(path: path, name: name)
            .first { $0.target.product == .appClip }
    }

    public func buildsForMacCatalyst(path: Path.AbsolutePath, name: String) -> Bool {
        guard target(path: path, name: name)?.target.supportsCatalyst ?? false else {
            return false
        }
        return allDependenciesSatisfy(from: .target(name: name, path: path)) { dependency in
            if let target = self.target(from: dependency) {
                return target.target.supportsCatalyst
            } else {
                // TODO: - Obtain this information from pre-compiled binaries
                // lipo -info should include "macabi" in the list of architectures
                return false
            }
        }
    }

    /// Filter based on edges
    public func directStaticDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphDependencyReference
    > {
        Set(
            graph.dependencies[.target(name: name, path: path)]?
                .compactMap { (dependency: GraphDependency) -> GraphDependencyReference? in
                    guard case let GraphDependency.target(dependencyName, dependencyPath, _) =
                        dependency,
                        let target = graph.projects[dependencyPath]?.targets[dependencyName],
                        target.product.isStatic
                    else {
                        return nil
                    }

                    return dependencyReference(
                        to: .target(name: dependencyName, path: dependencyPath),
                        from: .target(name: name, path: path)
                    )
                }
                ?? []
        )
    }

    public func embeddableFrameworks(path: Path.AbsolutePath, name: String) -> Set<
        GraphDependencyReference
    > {
        let cacheKey = GraphDependency.target(name: name, path: path)
        if let cached = embeddableFrameworksCache[cacheKey] {
            return cached
        }
        guard let target = target(path: path, name: name), canEmbedFrameworks(target: target.target)
        else { return Set() }

        var references = Set<GraphDependencyReference>()

        // Only the application that embeds a login item embeds its frameworks. For any other target, such as the UI tests
        // of a login item, the login item is a separate product, like an application.
        let embedsLoginItemFrameworks = target.target.product == .app
        let isSkippedLoginItem: (GraphDependency) -> Bool = { dependency in
            !embedsLoginItemFrameworks && self.testTarget(dependency: dependency) { $0.product == .loginItem }
        }

        // Precompiled frameworks
        var precompiledFrameworks = filterDependencies(
            from: .target(name: name, path: path),
            test: \.isPrecompiledDynamicAndLinkable,
            skip: or(canDependencyEmbedBinaries, or(isDependencyPrecompiledMacro, isSkippedLoginItem))
        )
        // Skip merged precompiled libraries from merging into the runnable binary
        if case let .manual(dependenciesToMerge) = target.target.mergedBinaryType {
            precompiledFrameworks =
                precompiledFrameworks
                    .filter {
                        !isXCFrameworkMerged(
                            dependency: $0, expectedMergedBinaries: dependenciesToMerge
                        )
                    }
        }
        references.formUnionPreferringRequiredStatus(
            precompiledFrameworks.lazy.compactMap {
                self.dependencyReference(
                    to: $0,
                    from: .target(name: name, path: path)
                )
            }
        )

        // Other targets' frameworks.
        var otherTargetFrameworks = filterDependencies(
            from: .target(name: name, path: path),
            test: isEmbeddableDependencyTarget,
            skip: { dependency in
                isSkippedLoginItem(dependency) || testTarget(dependency: dependency) { target in
                    canEmbedFrameworks(target: target) || target.product == .macro
                }
            }
        )

        if target.target.mergedBinaryType != .disabled {
            otherTargetFrameworks = otherTargetFrameworks.filter(
                isDependencyDynamicNonMergeableTarget
            )
        }

        references.formUnionPreferringRequiredStatus(
            otherTargetFrameworks.lazy.compactMap {
                self.dependencyReference(
                    to: $0,
                    from: .target(name: name, path: path)
                )
            }
        )

        // For hosted unit tests, subtract frameworks already embedded in the host app
        // to avoid duplicate embedding (and the runtime issues that follow). Frameworks
        // the test depends on but the host doesn't must still be embedded in the .xctest
        // bundle — otherwise dyld finds them in BUILT_PRODUCTS_DIR unsigned and a hardened
        // host process rejects them with a Team ID / signature mismatch at launch.
        // For standalone unit tests there is no host to load into, so embed nothing.
        if target.target.product == .unitTests {
            if let hostApp = unitTestHost(path: path, name: name) {
                references.subtract(
                    embeddableFrameworks(path: hostApp.path, name: hostApp.target.name)
                )
            } else {
                references = Set()
            }
        }

        embeddableFrameworksCache[cacheKey] = references
        return references
    }

    public func searchablePathDependencies(path: Path.AbsolutePath, name: String) throws -> Set<
        GraphDependencyReference
    > {
        let cacheKey = GraphDependency.target(name: name, path: path)
        if let cached = searchablePathDependenciesCache[cacheKey] {
            return cached
        }

        let staticXCFrameworksBehindDynamic = staticXCFrameworksLinkedByDynamicXCFrameworkDependencies(
            path: path,
            name: name
        )
        let staticReferences = staticXCFrameworksBehindDynamic.compactMap {
            dependencyReference(to: $0, from: .target(name: name, path: path))
        }

        let references = try linkableDependencies(path: path, name: name, shouldExcludeHostAppDependencies: false)
            .union(staticPrecompiledFrameworksDependencies(path: path, name: name))
            .union(transitiveStaticDependenciesOfDynamicFrameworkDependencies(path: path, name: name))
            .union(staticReferences)
        searchablePathDependenciesCache[cacheKey] = references
        return references
    }

    public func linkableDependencies(path: Path.AbsolutePath, name: String) throws -> Set<
        GraphDependencyReference
    > {
        try linkableDependencies(path: path, name: name, shouldExcludeHostAppDependencies: true)
    }

    public func packageProductsLinkedThroughStaticTargets(
        path: Path.AbsolutePath,
        name: String
    ) -> Set<GraphDependencyReference> {
        packageProducts(reachableFrom: .target(name: name, path: path), for: .build)
    }

    // swiftlint:disable:next function_body_length
    public func linkableDependencies(
        path: Path.AbsolutePath,
        name: String,
        shouldExcludeHostAppDependencies: Bool
    ) throws -> Set<GraphDependencyReference> {
        guard let target = target(path: path, name: name) else { return Set() }

        let targetGraphDependency = GraphDependency.target(name: name, path: path)
        // Only unit tests exclude their host's dependencies, so every other target shares one result for both values.
        let shouldExcludeHostAppDependencies = shouldExcludeHostAppDependencies && target.target.product == .unitTests
        let cacheKey = LinkableDependenciesKey(
            target: targetGraphDependency,
            shouldExcludeHostAppDependencies: shouldExcludeHostAppDependencies
        )
        if let cached = linkableDependenciesCache[cacheKey] {
            return cached
        }

        var references = Set<GraphDependencyReference>()

        // System libraries and frameworks
        if target.target.canLinkStaticProducts() {
            let transitiveSystemLibraries = transitiveStaticDependencies(
                from: targetGraphDependency
            )
            .flatMap { dependency -> [GraphDependencyReference] in
                let dependencies = self.graph.dependencies[dependency, default: []]
                return dependencies.compactMap {
                    dependencyDependency -> GraphDependencyReference? in
                    guard case GraphDependency.sdk = dependencyDependency else { return nil }
                    return dependencyReference(
                        to: dependencyDependency, from: targetGraphDependency
                    )
                }
            }
            references.formUnion(transitiveSystemLibraries)
        }

        // AppClip dependencies
        if target.target.isAppClip {
            let path = try systemFrameworkMetadataProvider.loadMetadata(
                sdkName: "AppClip.framework",
                status: .required,
                platform: .iOS,
                source: .system
            )
            .path
            references.formUnion([
                GraphDependencyReference.sdk(
                    path: path,
                    status: .required,
                    source: .system,
                    condition: .when([.ios])
                ),
            ])
        }

        // Direct system libraries and frameworks
        let directSystemLibrariesAndFrameworks = graph.dependencies[
            targetGraphDependency, default: []
        ]
        .compactMap { dependency -> GraphDependencyReference? in
            guard case GraphDependency.sdk = dependency else { return nil }
            return dependencyReference(to: dependency, from: targetGraphDependency)
        }
        references.formUnion(directSystemLibrariesAndFrameworks)

        let precompiledDynamicLibrariesAndFrameworks = precompiledDynamicLibrariesAndFrameworks(
            path: path,
            name: name
        )

        // Static xcframeworks reached through a dynamic xcframework are intentionally NOT
        // linked at the consumer level. The dynamic xcframework already absorbed their symbols
        // during its build; relinking here causes duplicate symbols and breaks libraries with
        // global state (e.g. FirebaseApp's singleton registry). Module visibility for these
        // statics is provided through `searchablePathDependencies` instead.
        let staticXCFrameworksLinkedByDynamicXCFrameworkDependencies = staticXCFrameworksLinkedByDynamicXCFrameworkDependencies(
            path: path,
            name: name
        )

        let libraryDependenciesLinkedByStaticXCFrameworks =
            staticXCFrameworksLinkedByDynamicXCFrameworkDependencies.flatMap {
                guard let dependencies = dependencies[$0] else { return [GraphDependency]() }
                return dependencies.filter {
                    if case GraphDependency.sdk = $0 { true } else { false }
                }
            }

        let precompiledLibrariesAndFrameworks =
            (
                precompiledDynamicLibrariesAndFrameworks
                    + libraryDependenciesLinkedByStaticXCFrameworks
            )
            .compactMap { dependencyReference(to: $0, from: targetGraphDependency) }

        references.formUnion(Set(precompiledLibrariesAndFrameworks))

        // Static libraries and frameworks / Static libraries' dynamic libraries
        if target.target.canLinkStaticProducts() {
            let transitiveStaticTargetReferences = transitiveStaticDependencies(
                from: targetGraphDependency
            )

            // Exclude any static products linked in a host application
            // however, for search paths it's fine to keep them included
            let hostApplication: GraphTarget? = if target.target.product == .unitTests, shouldExcludeHostAppDependencies {
                unitTestHost(path: path, name: name)
            } else {
                nil
            }
            let hostApplicationStaticTargets: Set<GraphDependency>
            if let hostApplication {
                hostApplicationStaticTargets =
                    transitiveStaticDependencies(
                        from: .target(name: hostApplication.target.name, path: hostApplication.project.path)
                    )
            } else {
                hostApplicationStaticTargets = Set()
            }

            let staticDependenciesDynamicLibrariesAndFrameworks =
                transitiveStaticTargetReferences.flatMap { dependency in
                    self.graph.dependencies[dependency, default: []]
                        .lazy
                        .filter(\.isTarget)
                        .filter(isEmbeddableDependencyTarget)
                }

            let staticDependenciesPrecompiledLibrariesAndFrameworks =
                transitiveStaticTargetReferences.flatMap { dependency in
                    self.graph.dependencies[dependency, default: []]
                        .lazy
                        .filter { $0.isPrecompiled && $0.isLinkable }
                }

            let allDependencies =
                (
                    transitiveStaticTargetReferences
                        + staticDependenciesDynamicLibrariesAndFrameworks
                        + staticDependenciesPrecompiledLibrariesAndFrameworks
                )

            references.formUnion(
                allDependencies
                    .compactMap { dependencyReference(to: $0, from: targetGraphDependency) }
            )
            references.subtract(
                hostApplicationStaticTargets
                    .compactMap { dependencyReference(to: $0, from: targetGraphDependency) }
            )

            var linkedPackageProducts = packageProducts(reachableFrom: targetGraphDependency, for: .link)
            if let hostApplication {
                let hostDependency = GraphDependency.target(name: hostApplication.target.name, path: hostApplication.project.path)
                let dynamicProductPlatforms = dynamicPackageProductPlatforms(
                    reachableFrom: targetGraphDependency,
                    defaultPlatformFilters: target.target.dependencyPlatformFilters
                ).merging(dynamicPackageProductPlatforms(
                    reachableFrom: hostDependency,
                    defaultPlatformFilters: hostApplication.target.dependencyPlatformFilters
                )) { $0.union($1) }
                linkedPackageProducts = packageProductsExcludingProductsLinkedByHost(
                    linkedPackageProducts,
                    hostPackageProducts: packageProducts(reachableFrom: hostDependency, for: .link),
                    dynamicProductPlatforms: dynamicProductPlatforms,
                    targetPlatformFilters: target.target.dependencyPlatformFilters,
                    hostPlatformFilters: hostApplication.target.dependencyPlatformFilters
                )
            }
            references.formUnion(linkedPackageProducts)
        }

        // Link dynamic libraries and frameworks
        let dynamicLibrariesAndFrameworks = graph.dependencies[
            .target(name: name, path: path), default: []
        ]
        .filter(or(isDependencyDynamicLibrary, isDependencyFramework))
        .compactMap { dependencyReference(to: $0, from: targetGraphDependency) }

        references.formUnion(dynamicLibrariesAndFrameworks)

        linkableDependenciesCache[cacheKey] = references
        return references
    }

    /// What a package product walk collects the package products for.
    private enum PackageProductsPurpose {
        /// The package products a static target needs built to compile. The walk goes through every xcframework:
        /// a cached binary still imports the package products of the target it replaced, and unlike a dynamic
        /// target, nothing builds them for it.
        case build
        /// The package products a target links. The walk goes through static xcframeworks only, the same way their
        /// archives are linked. A dynamic xcframework already contains its package products.
        case link
    }

    private func packageProducts(
        reachableFrom rootDependency: GraphDependency,
        for purpose: PackageProductsPurpose
    ) -> Set<GraphDependencyReference> {
        Set(packageProductConditions(reachableFrom: rootDependency, for: purpose).compactMap { dependency, condition in
            guard case let .packageProduct(_, product, _) = dependency,
                  case let .condition(platformCondition) = condition
            else {
                return nil
            }
            return GraphDependencyReference.packageProduct(
                product: product,
                condition: platformCondition
            )
        })
    }

    /// The platforms each package product is reachable on from the dependency, memoised per dependency because the
    /// targets built from source commonly share one closure of cached xcframeworks. Dependencies are computed in
    /// post-order, so every dependency the walk goes through is computed before the dependencies that reach it.
    private func packageProductConditions(
        reachableFrom rootDependency: GraphDependency,
        for purpose: PackageProductsPurpose
    ) -> [GraphDependency: PlatformCondition.CombinationResult] {
        let cache = switch purpose {
        case .build: packageProductsToBuildCache
        case .link: packageProductsToLinkCache
        }
        if let cached = cache[rootDependency] {
            return cached
        }

        var stack: [(dependency: GraphDependency, isExpanded: Bool)] = [(rootDependency, false)]
        var expanded = Set<GraphDependency>()
        while let (dependency, isExpanded) = stack.popLast() {
            guard cache[dependency] == nil else { continue }
            let children = graph.dependencies[dependency, default: []]

            if !isExpanded {
                guard expanded.insert(dependency).inserted else { continue }
                stack.append((dependency, true))
                for child in children where cache[child] == nil && packageProductWalk(for: purpose, entersInto: child) {
                    stack.append((child, false))
                }
                continue
            }

            var conditions: [GraphDependency: PlatformCondition.CombinationResult] = [:]
            for child in children {
                let edgeCondition = graph.dependencyConditions[(dependency, child)]
                switch child {
                case .packageProduct(_, _, .runtime), .packageProduct(_, _, .runtimeEmbedded),
                     .packageProduct(_, _, .runtimeDynamic), .packageProduct(_, _, .runtimeDynamicEmbedded):
                    conditions[child] = conditions[child, default: .incompatible].combineWith(.condition(edgeCondition))
                default:
                    guard packageProductWalk(for: purpose, entersInto: child),
                          let childConditions = cache[child]
                    else { continue }
                    for (packageProduct, childCondition) in childConditions {
                        let condition = intersection(childCondition, with: edgeCondition)
                        guard condition != .incompatible else { continue }
                        conditions[packageProduct] = conditions[packageProduct, default: .incompatible]
                            .combineWith(condition)
                    }
                }
            }
            cache[dependency] = conditions
        }
        return cache[rootDependency] ?? [:]
    }

    private func packageProductWalk(for purpose: PackageProductsPurpose, entersInto dependency: GraphDependency) -> Bool {
        switch dependency {
        case .target:
            return !isPackageProductLinkingBoundary(dependency)
        case .xcframework:
            return purpose == .build || !isPackageProductLinkingBoundary(dependency)
        case .bundle, .framework, .foreignBuildOutput, .library, .macro, .packageProduct, .sdk:
            return false
        }
    }

    private func isPackageProductLinkingBoundary(_ dependency: GraphDependency) -> Bool {
        canDependencyLinkStaticProducts(dependency: dependency)
            || testTarget(dependency: dependency) { $0.product.isDynamic }
    }

    /// A host links dynamic products but does not contain their symbols. Hints on either consumer
    /// therefore prevent host subtraction, only on the platforms where the hinted product is reachable.
    private func dynamicPackageProductPlatforms(
        reachableFrom rootDependency: GraphDependency,
        defaultPlatformFilters: PlatformFilters
    ) -> [String: PlatformFilters] {
        var platformsByProduct: [String: PlatformFilters] = [:]
        for (dependency, condition) in packageProductConditions(reachableFrom: rootDependency, for: .link) {
            guard case let .packageProduct(_, product, type) = dependency,
                  type == .runtimeDynamic || type == .runtimeDynamicEmbedded,
                  case let .condition(platformCondition) = condition
            else { continue }
            platformsByProduct[product, default: []].formUnion(
                resolvedPlatformFilters(platformCondition, default: defaultPlatformFilters)
            )
        }
        return platformsByProduct
    }

    private func packageProductsExcludingProductsLinkedByHost(
        _ packageProducts: Set<GraphDependencyReference>,
        hostPackageProducts: Set<GraphDependencyReference>,
        dynamicProductPlatforms: [String: PlatformFilters],
        targetPlatformFilters: PlatformFilters,
        hostPlatformFilters: PlatformFilters
    ) -> Set<GraphDependencyReference> {
        var hostProductConditions: [String: PlatformCondition.CombinationResult] = [:]
        for case let .packageProduct(product, condition) in hostPackageProducts {
            hostProductConditions[product] = hostProductConditions[
                product,
                default: .incompatible
            ].combineWith(.condition(condition))
        }

        return Set(packageProducts.compactMap { packageProduct in
            guard case let .packageProduct(product, condition) = packageProduct,
                  case let .condition(hostCondition) = hostProductConditions[product]
            else {
                return packageProduct
            }

            let requiredPlatformFilters = resolvedPlatformFilters(
                condition,
                default: targetPlatformFilters
            )
            let providedPlatformFilters = resolvedPlatformFilters(
                hostCondition,
                default: hostPlatformFilters
            ).subtracting(dynamicProductPlatforms[product, default: []])
            let remainingPlatformFilters = requiredPlatformFilters.subtracting(providedPlatformFilters)
            guard !remainingPlatformFilters.isEmpty else { return nil }

            return .packageProduct(
                product: product,
                condition: remainingPlatformFilters == requiredPlatformFilters
                    ? condition
                    : .when(remainingPlatformFilters)
            )
        })
    }

    private func resolvedPlatformFilters(
        _ condition: PlatformCondition?,
        default platformFilters: PlatformFilters
    ) -> PlatformFilters {
        condition?.platformFilters
            ?? (platformFilters.isEmpty ? Set(PlatformFilter.allCases) : platformFilters)
    }

    private func intersection(
        _ accumulatedCondition: PlatformCondition.CombinationResult,
        with edgeCondition: PlatformCondition?
    ) -> PlatformCondition.CombinationResult {
        switch accumulatedCondition {
        case .incompatible:
            return .incompatible
        case let .condition(.some(condition)):
            return condition.intersection(edgeCondition)
        case .condition(nil):
            return .condition(edgeCondition)
        }
    }

    private func precompiledDynamicLibrariesAndFrameworks(
        path: Path.AbsolutePath,
        name: String
    ) -> [GraphDependency] {
        let cacheKey = GraphDependency.target(name: name, path: path)
        if let cached = precompiledDynamicLibrariesAndFrameworksCache[cacheKey] {
            return cached
        }

        // Precompiled libraries and frameworks
        let precompiled = Set(
            graph.dependencies[.target(name: name, path: path), default: []]
                .lazy
                .filter(\.isPrecompiled)
        )

        // Traversed from all roots at once so the closure below them is walked a single time rather than once per
        // root. On a binary-cache-substituted graph every replaced dependency is precompiled and they largely share
        // the same closure, which made the per-root walk quadratic.
        let precompiledDependencies = filterDependencies(from: precompiled)

        let result: [GraphDependency] = precompiled.union(precompiledDependencies)
            .filter(\.isPrecompiledDynamicAndLinkable)
        precompiledDynamicLibrariesAndFrameworksCache[cacheKey] = result
        return result
    }

    public func staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> Set<GraphDependency> {
        staticXCFrameworks(
            behindDynamicXCFrameworksOf: path,
            name: name,
            cache: staticObjcXCFrameworksBehindXCFrameworkCache,
            test: {
                $0.xcframeworkDependency?.linking == .static &&
                    $0.xcframeworkDependency?.swiftModules.isEmpty == true &&
                    $0.xcframeworkDependency?.moduleMaps.isEmpty == false
            }
        )
    }

    /// The static xcframeworks that `test` selects from behind the target's dynamic xcframework dependencies.
    ///
    /// The walk is cached per root xcframework rather than per target. Unioning the per-root walks matches what a
    /// single walk over all the roots returns: the walk only ever reaches xcframeworks, and a root cannot satisfy
    /// `test` because the roots are the dynamic xcframeworks while `test` selects static ones. Caching per root is
    /// what makes this cheap on a binary-cache-substituted graph, where hundreds of targets link the same artifacts.
    private func staticXCFrameworks(
        behindDynamicXCFrameworksOf path: Path.AbsolutePath,
        name: String,
        cache: GraphCache<GraphDependency, Set<GraphDependency>>,
        test: (GraphDependency) -> Bool
    ) -> Set<GraphDependency> {
        var references: Set<GraphDependency> = []
        for root in precompiledDynamicLibrariesAndFrameworks(path: path, name: name)
            where root.xcframeworkDependency != nil
        {
            if let cached = cache[root] {
                references.formUnion(cached)
                continue
            }
            let reachable = filterDependencies(
                from: root,
                test: test,
                skip: { $0.xcframeworkDependency == nil }
            )
            cache[root] = reachable
            references.formUnion(reachable)
        }
        return references
    }

    public func staticXCFrameworksLinkedByDynamicXCFrameworkDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> Set<GraphDependency> {
        let cacheKey = GraphDependency.target(name: name, path: path)
        if let cached = staticSwiftXCFrameworksBehindDynamicXCFrameworksCache[cacheKey] {
            return cached
        }
        let result = staticXCFrameworks(
            behindDynamicXCFrameworksOf: path,
            name: name,
            cache: staticXCFrameworksBehindXCFrameworkCache,
            test: {
                $0.xcframeworkDependency?.linking == .static &&
                    $0.xcframeworkDependency?.swiftModules.isEmpty == false
            }
        )
        staticSwiftXCFrameworksBehindDynamicXCFrameworksCache[cacheKey] = result
        return result
    }

    /// Static Objective-C xcframeworks (that ship their own module map) reachable in *this* graph
    /// from the target through targets that no longer exist in `currentGraph`. Those targets
    /// were replaced by cached xcframeworks; their `.swiftmodule` still imports the static
    /// xcframework's module, but the cache substitution can drop the graph edge that pointed
    /// at the static xcframework, so `staticObjcXCFrameworksLinkedByDynamicXCFrameworkDependencies`
    /// on the substituted graph misses it. Walking from the source graph recovers it.
    public func staticObjcXCFrameworksReachableViaCachedTargets(
        path: Path.AbsolutePath,
        name: String,
        currentGraph: Graph
    ) -> Set<GraphDependency> {
        reachableStaticXCFrameworksViaCachedTargets(
            path: path,
            name: name,
            currentGraph: currentGraph,
            cache: staticObjcXCFrameworksReachableViaCachedTargetsCache,
            includes: { xcframework in
                xcframework.linking == .static
                    && xcframework.swiftModules.isEmpty
                    && !xcframework.moduleMaps.isEmpty
            }
        )
    }

    /// Static Swift xcframeworks reachable in *this* graph from the target through targets
    /// that no longer exist in `currentGraph`. Sister to `staticObjcXCFrameworksReachableViaCachedTargets`
    /// for the Swift-module flavour: the mapper wires `FRAMEWORK_SEARCH_PATHS` for consumers of a
    /// cached dynamic xcframework whose `.swiftmodule` interface still `import`s a static Swift
    /// xcframework, and the same substitution edge-drop can happen on that route too.
    public func staticSwiftXCFrameworksReachableViaCachedTargets(
        path: Path.AbsolutePath,
        name: String,
        currentGraph: Graph
    ) -> Set<GraphDependency> {
        reachableStaticXCFrameworksViaCachedTargets(
            path: path,
            name: name,
            currentGraph: currentGraph,
            cache: staticSwiftXCFrameworksReachableViaCachedTargetsCache,
            includes: { xcframework in
                xcframework.linking == .static && !xcframework.swiftModules.isEmpty
            }
        )
    }

    /// Iterative, per-node memoised walk from a source-graph target. Traversal stops at static
    /// xcframeworks (terminal) and at descendant targets that survive in `currentGraph` (they
    /// contribute their own settings through the current-graph walkers; walking through them
    /// here would double-count). The starting target is the surviving root, and the walk starts
    /// only from its children that were replaced by cached binaries. A static xcframework the
    /// root links itself is not behind a cached target: Xcode processes it for the root.
    ///
    /// The cache stores the standard per-node reachable set (with the terminal check applied),
    /// so a node cached during one target's walk can be reused as a descendant of another
    /// target's walk. Every visited node is visited once across all sibling targets, so the
    /// mapper's cost stays linear in the graph, not in (targets × graph).
    private func reachableStaticXCFrameworksViaCachedTargets(
        path: Path.AbsolutePath,
        name: String,
        currentGraph: Graph,
        cache: GraphCache<GraphDependency, Set<GraphDependency>>,
        includes: (GraphDependency.XCFramework) -> Bool
    ) -> Set<GraphDependency> {
        let root: GraphDependency = .target(name: name, path: path)
        guard let rootChildren = graph.dependencies[root]?.filter({ child in
            guard case let .target(childName, childPath, _) = child else { return false }
            return currentGraph.projects[childPath]?.targets[childName] == nil
        }) else { return [] }

        func terminal(_ node: GraphDependency) -> Bool {
            if case let .xcframework(xcframework) = node, xcframework.linking == .static {
                return true
            }
            if case let .target(dependencyName, dependencyPath, _) = node {
                return currentGraph.projects[dependencyPath]?.targets[dependencyName] != nil
            }
            return false
        }

        // Iterative post-order DFS from each root child. A node is pushed back as expanded below
        // its uncached children, so its set is computed only after every child it unions is
        // cached. Traversal stops at terminals and at nodes already cached. The root itself is
        // not enqueued, so the cache always holds the "descendant" semantics.
        var visited = Set<GraphDependency>()
        var stack: [(node: GraphDependency, expanded: Bool)] = rootChildren.map { ($0, false) }
        while let (node, expanded) = stack.popLast() {
            if expanded {
                var result: Set<GraphDependency> = []
                if case let .xcframework(xcframework) = node, includes(xcframework) {
                    result.insert(node)
                }
                if !terminal(node) {
                    for child in graph.dependencies[node, default: []] {
                        if let childResult = cache[child] {
                            result.formUnion(childResult)
                        }
                    }
                }
                cache[node] = result
                continue
            }
            guard cache[node] == nil, visited.insert(node).inserted else { continue }
            stack.append((node, true))
            guard !terminal(node) else { continue }
            for child in graph.dependencies[node, default: []] where cache[child] == nil {
                stack.append((child, false))
            }
        }

        // Combine the root's children's cached sets. The root itself never matches `includes`
        // (roots are targets, not xcframeworks) and it's never terminal for its own traversal.
        var result: Set<GraphDependency> = []
        for child in rootChildren {
            if let childResult = cache[child] {
                result.formUnion(childResult)
            }
        }
        return result
    }

    public func schemeRunnableTarget(scheme: Scheme) -> GraphTarget? {
        let specifiedExecutableTarget = scheme.runAction?.executable
        let defaultTarget = scheme.buildAction?.targets.first
        guard let target = specifiedExecutableTarget ?? defaultTarget else { return nil }
        guard let graphTarget = self.target(path: target.projectPath, name: target.name) else { return nil }
        return graphTarget.target.product.runnable ? graphTarget : nil
    }

    public func copyProductDependencies(path: Path.AbsolutePath, name: String) -> Set<GraphDependencyReference> {
        guard let target = target(path: path, name: name) else { return Set() }

        var dependencies = Set<GraphDependencyReference>()

        if target.target.product.isStatic {
            dependencies.formUnion(directStaticDependencies(path: path, name: name))
            dependencies.formUnion(
                staticPrecompiledXCFrameworksDependencies(path: path, name: name)
            )
        }

        dependencies.formUnion(
            executableNonLocalDependencies(path: path, targetName: target.target.name)
        )
        dependencies.formUnion(resourceBundleDependencies(path: path, name: name))

        return Set(dependencies)
    }

    /// The targets whose `linkableDependencies` (without excluding the host app's dependencies) or
    /// `copyProductDependencies` contain the static xcframework at `path`, each with the condition of that reference.
    ///
    /// Filtering those two calls for every target walks the graph forwards once per target, which is quadratic on
    /// deep graphs. This walks backwards from the xcframework instead, through the same intermediate dependencies the
    /// forward walks go through: the ones that do not link static products for `linkableDependencies`, and static
    /// precompiled ones for `copyProductDependencies`.
    public func targetsProcessingStaticXCFramework(at path: Path.AbsolutePath) -> Set<GraphTargetReference> {
        let dependents = dependentsByDependency()
        var references = Set<GraphTargetReference>()
        let xcframeworks = dependents.keys.filter {
            guard case let .xcframework(xcframework) = $0 else { return false }
            return xcframework.path == path && xcframework.linking == .static
        }
        for xcframework in xcframeworks {
            let linkingTargets = targets(
                dependingOn: xcframework,
                in: dependents,
                isTarget: { $0.canLinkStaticProducts() },
                throughDependency: isWalkedThroughByStaticLinking
            )
            let copyingTargets = targets(
                dependingOn: xcframework,
                in: dependents,
                isTarget: { $0.product.isStatic },
                throughDependency: isWalkedThroughByStaticXCFrameworkCopying
            )
            for graphTarget in linkingTargets.union(copyingTargets) {
                guard case let .condition(condition) = combinedCondition(
                    to: xcframework,
                    from: .target(name: graphTarget.target.name, path: graphTarget.path)
                ) else { continue }
                references.insert(GraphTargetReference(target: graphTarget, condition: condition))
            }
        }
        return references
    }

    /// The targets `isTarget` selects among the dependents of `dependency`, walking up through the dependents
    /// `throughDependency` selects.
    private func targets(
        dependingOn dependency: GraphDependency,
        in dependents: [GraphDependency: [GraphDependency]],
        isTarget: (Target) -> Bool,
        throughDependency: (GraphDependency) -> Bool
    ) -> Set<GraphTarget> {
        var targets = Set<GraphTarget>()
        var visited: Set<GraphDependency> = [dependency]
        var stack = [dependency]
        while let node = stack.popLast() {
            for dependent in dependents[node, default: []] {
                if let graphTarget = target(from: dependent), isTarget(graphTarget.target) {
                    targets.insert(graphTarget)
                }
                if throughDependency(dependent), visited.insert(dependent).inserted {
                    stack.append(dependent)
                }
            }
        }
        return targets
    }

    private func dependentsByDependency() -> [GraphDependency: [GraphDependency]] {
        dependentsByDependencyCache.mutate { cache in
            if let cache {
                return cache
            }
            var dependents: [GraphDependency: [GraphDependency]] = [:]
            for (dependency, dependencies) in graph.dependencies {
                for child in dependencies {
                    dependents[child, default: []].append(dependency)
                }
            }
            cache = dependents
            return dependents
        }
    }

    public func executableDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> Set<GraphDependencyReference> {
        let validProducts: [Product] = [.app]
        return Set(
            directNonLocalTargetDependencies(path: path, name: name)
                .filter { validProducts.contains($0.target.product) }
                .map { GraphDependencyReference.product(target: $0.target.name, productName: $0.target.productNameWithExtension) }
        )
    }

    public func directSwiftMacroExecutables(path: Path.AbsolutePath, name: String) -> Set<
        GraphDependencyReference
    > {
        let dependencies = directTargetDependencies(path: path, name: name)
            .filter { $0.target.product == .macro }
            .map {
                GraphDependencyReference.product(
                    target: $0.target.name,
                    productName: $0.target.productName,
                    condition: .when([.macos])
                )
            }

        return Set(dependencies)
    }

    public func directSwiftMacroTargets(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        let dependencies = directTargetDependencies(path: path, name: name)
            .filter {
                [.staticFramework, .framework, .dynamicLibrary, .staticLibrary].contains(
                    $0.target.product
                )
            }
            .filter {
                self.directSwiftMacroExecutables(
                    path: $0.graphTarget.path, name: $0.graphTarget.target.name
                ).count != 0
            }
        return Set(dependencies)
    }

    public func allSwiftMacroTargets(path: Path.AbsolutePath, name: String) -> Set<GraphTarget> {
        var dependencies = allTargetDependencies(path: path, name: name)
            .filter {
                [.staticFramework, .framework, .dynamicLibrary, .staticLibrary].contains(
                    $0.target.product
                )
            }
            .filter {
                self.directSwiftMacroExecutables(path: $0.path, name: $0.target.name).count != 0
            }

        if let target = target(path: path, name: name),
           !directSwiftMacroExecutables(path: path, name: name).isEmpty
        {
            dependencies.insert(target)
        }

        return Set(dependencies)
    }

    /// What a library or xcframework contributes to the header and Swift include paths of the targets that depend on it,
    /// directly or transitively.
    private struct LibrarySearchPaths {
        var publicHeaders: [Path.AbsolutePath] = []
        /// Each Swift include path, with the platform a target has to build for to see it, or `nil` for every target.
        var swiftIncludePaths: [(includePath: SwiftIncludePath, platformFilter: PlatformFilter?)] = []
    }

    /// The `LibrarySearchPaths` of every library and xcframework below `dependency`.
    ///
    /// Each target reaches most of the same libraries and xcframeworks, so what each one contributes is derived once and
    /// cached by dependency number, rather than for every target that reaches it.
    private func librarySearchPaths(reachableFrom dependency: GraphDependency) -> [LibrarySearchPaths] {
        let index = dependencyIndex()
        let numbers = reachableDependencyNumbers(
            from: dependency,
            index: index,
            cache: librariesAndXCFrameworksCache,
            test: { dependency in
                switch dependency {
                case .library, .xcframework:
                    return true
                case .bundle, .framework, .sdk, .target, .packageProduct, .macro, .foreignBuildOutput:
                    return false
                }
            },
            skip: { _ in false }
        )
        return numbers.map { number in
            if let cached = librarySearchPathsCache[number] { return cached }
            let searchPaths = Self.librarySearchPaths(of: index.dependencies[number])
            librarySearchPathsCache[number] = searchPaths
            return searchPaths
        }
    }

    private static func librarySearchPaths(of dependency: GraphDependency) -> LibrarySearchPaths {
        var searchPaths = LibrarySearchPaths()
        switch dependency {
        case let .library(_, publicHeaders, _, _, swiftModuleMapPath):
            searchPaths.publicHeaders = [publicHeaders]
            if let swiftModuleMapPath {
                searchPaths.swiftIncludePaths = [(SwiftIncludePath(path: swiftModuleMapPath.removingLastComponent()), nil)]
            }
        case let .xcframework(xcframework):
            // Xcode's `ProcessXCFramework` already extracts the SDK-matching slice's headers — including
            // any `module.modulemap` — into `$(BUILT_PRODUCTS_DIR)/include`, which is on the header search
            // path. Re-adding every slice's `Headers` for an xcframework that ships a module map puts
            // additional copies of the same module on the search path, and the compiler fails with
            // "redefinition of module 'X'". Such xcframeworks rely on the `include/` copy instead; only
            // module-map-less xcframeworks (e.g. cached Swift/library products) still need the headers.
            if xcframework.moduleMaps.isEmpty {
                searchPaths.publicHeaders = xcframework.infoPlist.libraries.compactMap { library in
                    guard let headersPath = library.headersPath else { return nil }
                    return try? AbsolutePath(validating: library.identifier, relativeTo: xcframework.path)
                        .appending(headersPath)
                }
            }
            // Every slice ships a `.swiftmodule` with the same name, so each one is only exposed to its own SDK.
            if xcframework.infoPlist.libraries.contains(where: { ["a", "dylib"].contains($0.path.extension) }) {
                searchPaths.swiftIncludePaths = xcframework.swiftModules.map { swiftModulePath in
                    let includePath = if swiftModulePath.parentDirectory.extension == "swiftmodule" {
                        swiftModulePath.parentDirectory.parentDirectory
                    } else {
                        swiftModulePath.parentDirectory
                    }
                    let libraryIdentifier = includePath.relative(to: xcframework.path).components.first
                    guard let library = xcframework.infoPlist.libraries.first(where: { $0.identifier == libraryIdentifier })
                    else { return (SwiftIncludePath(path: includePath), nil) }
                    return (SwiftIncludePath(path: includePath, sdkCondition: library.sdkCondition), library.platformFilter)
                }
            }
        case .bundle, .framework, .sdk, .target, .packageProduct, .macro, .foreignBuildOutput:
            break
        }
        return searchPaths
    }

    public func librariesPublicHeadersFolders(path: Path.AbsolutePath, name: String) -> Set<
        Path.AbsolutePath
    > {
        Set(librarySearchPaths(reachableFrom: .target(name: name, path: path)).flatMap(\.publicHeaders))
    }

    public func librariesSearchPaths(path: Path.AbsolutePath, name: String) throws -> Set<
        Path.AbsolutePath
    > {
        let directDependencies = graph.dependencies[.target(name: name, path: path), default: []]
        let directDependenciesLibraryPaths = directDependencies.compactMap {
            dependency -> Path.AbsolutePath? in
            guard case let GraphDependency.library(path, _, _, _, _) = dependency else {
                return nil
            }
            return path
        }

        // In addition to any directly linked libraries, search paths for any transitivley linked libraries
        // are also needed.
        let linkedLibraryPaths: [Path.AbsolutePath] = try linkableDependencies(
            path: path,
            name: name,
            shouldExcludeHostAppDependencies: false
        ).compactMap { dependency in
            switch dependency {
            case let .library(path: path, linking: _, architectures: _, product: _, condition: _):
                return path
            default:
                return nil
            }
        }

        return Set(
            (directDependenciesLibraryPaths + linkedLibraryPaths).compactMap {
                $0.removingLastComponent()
            }
        )
    }

    public func librariesSwiftIncludePaths(path: Path.AbsolutePath, name: String) -> Set<SwiftIncludePath> {
        let targetPlatformFilters = target(path: path, name: name).map { Set($0.target.destinations.map(\.platformFilter)) }
        var includePaths = Set<SwiftIncludePath>()
        for searchPaths in librarySearchPaths(reachableFrom: .target(name: name, path: path)) {
            for (includePath, platformFilter) in searchPaths.swiftIncludePaths {
                // Mac Catalyst and macOS slices share `sdk=macosx*`, so only the one the target builds for is kept.
                if let platformFilter, let targetPlatformFilters, !targetPlatformFilters.contains(platformFilter) {
                    continue
                }
                includePaths.insert(includePath)
            }
        }
        return includePaths
    }

    public func runPathSearchPaths(path: Path.AbsolutePath, name: String) -> Set<Path.AbsolutePath> {
        guard let target = target(path: path, name: name),
              canEmbedFrameworks(target: target.target),
              target.target.product == .unitTests,
              unitTestHost(path: path, name: name) == nil
        else {
            return Set()
        }

        var references: Set<Path.AbsolutePath> = Set([])

        let from = GraphDependency.target(name: name, path: path)
        let precompiledFrameworksPaths = filterDependencies(
            from: from,
            test: { $0.isPrecompiledDynamicAndLinkable },
            skip: canDependencyEmbedBinaries
        )
        .lazy
        .compactMap { (dependency: GraphDependency) -> Path.AbsolutePath? in
            switch dependency {
            // The directory containing an .xcframework can't resolve `@rpath/<Name>.framework/<Name>`; the test
            // runner loads the processed slice from BUILT_PRODUCTS_DIR instead. Each binary-cached xcframework lives
            // in its own directory, so one run path per xcframework exceeds dyld's 256 LC_RPATH limit on large graphs.
            case .xcframework: return nil
            case let .framework(path, _, _, _, _, _, _): return path
            case let .foreignBuildOutput(output): return output.path.extension == "xcframework" ? nil : output.path
            case .macro: return nil
            case .library: return nil
            case .bundle: return nil
            case .packageProduct: return nil
            case .target: return nil
            case .sdk: return nil
            }
        }
        .map(\.parentDirectory)

        references.formUnion(precompiledFrameworksPaths)
        return references
    }

    public func hostTargetFor(path: Path.AbsolutePath, name: String) -> GraphTarget? {
        guard let project = graph.projects[path] else { return nil }
        let targets = project.targets

        return targets.values.compactMap { target -> GraphTarget? in
            let dependencies = self.graph.dependencies[
                .target(name: target.name, path: path), default: Set()
            ]
            let dependsOnTarget = dependencies.contains(where: { dependency in
                // swiftlint:disable:next identifier_name
                guard case let GraphDependency.target(_name, _path, _) = dependency else {
                    return false
                }
                return _name == name && _path == path
            })
            let graphTarget = GraphTarget(path: path, target: target, project: project)
            return dependsOnTarget ? graphTarget : nil
        }.first
    }

    public func allProjectDependencies(path: Path.AbsolutePath) throws -> Set<
        GraphDependencyReference
    > {
        let projectName = projects[path]?.name ?? path.basename
        let targets = targets(at: path)
        if targets.isEmpty { return Set() }
        Logger.current.debug("allProjectDependencies: \(projectName) with \(targets.count) targets")
        // Linkable dependencies. Each target's are independent of the others', and the traversals they share are cached.
        let referencesByTarget = try Array(targets).map(context: .concurrent) { target in
            try linkableDependencies(path: path, name: target.target.name)
                .union(embeddableFrameworks(path: path, name: target.target.name))
                .union(copyProductDependencies(path: path, name: target.target.name))
        }
        let references = referencesByTarget.reduce(into: Set<GraphDependencyReference>()) { $0.formUnion($1) }
        Logger.current.debug("allProjectDependencies: \(projectName) finished with \(references.count) refs")
        return references
    }

    public func needsEnableTestingSearchPaths(path: Path.AbsolutePath, name: String) -> Bool {
        var cache: [GraphTarget: Bool] = [:]

        // swiftlint:disable:next identifier_name
        func _needsEnableTestingSearchPaths(
            path: Path.AbsolutePath,
            name: String
        ) -> Bool {
            // Target could not be created, something must be wrong
            guard let target = target(path: path, name: name) else {
                return false
            }

            // If a cache value is already present use it
            if let cacheValue = cache[target] {
                return cacheValue
            }

            // Find all target dependencies
            let allTargetDependencies = allTargetDependencies(
                path: path,
                name: name
            )

            // Check whether the current target depends on XCTest
            let currentTargetDependsOnXCTest = dependsOnXCTest(path: path, name: name)

            // If there are no further dependencies cache the value for the current target and return the value of it
            guard !allTargetDependencies.isEmpty else {
                cache[target] = currentTargetDependsOnXCTest
                return currentTargetDependsOnXCTest
            }

            // If there are dependencies found, we need to traverse deeper down the graph
            var enable: Bool? // placeholder when we find a dependency that needs to enable testing paths
            for dependency in allTargetDependencies {
                let needs = _needsEnableTestingSearchPaths(
                    path: dependency.path, name: dependency.target.name
                )

                if needs {
                    cache[dependency] = true
                    enable = true
                    break
                } else {
                    cache[dependency] = false
                }
            }

            // Either found a value or we use the one from the current target
            let result = enable ?? currentTargetDependsOnXCTest

            cache[target] = result
            return result
        }

        return _needsEnableTestingSearchPaths(path: path, name: name)
    }

    public func dependsOnXCTest(path: Path.AbsolutePath, name: String) -> Bool {
        guard let target = target(path: path, name: name) else {
            return false
        }
        if target.target.product.testsBundle {
            return true
        }
        if target.target.settings?.base["ENABLE_TESTING_SEARCH_PATHS"] == "YES" {
            return true
        }
        guard let directDependencies = dependencies[.target(name: name, path: path)] else {
            return false
        }
        return directDependencies.contains(where: { dependency in
            switch dependency {
            case .sdk(name: "XCTest.framework", path: _, status: _, source: _):
                return true
            default:
                return false
            }
        })
    }

    public func prebuiltDependencies(for rootDependency: GraphDependency) -> Set<GraphDependency> {
        filterDependencies(
            from: rootDependency,
            test: \.isPrecompiled
        )
    }

    public func targetsWithExternalDependencies() -> Set<GraphTarget> {
        allInternalTargets().filter {
            directTargetExternalDependencies(path: $0.path, name: $0.target.name).count != 0
        }
    }

    public func directTargetExternalDependencies(path: Path.AbsolutePath, name: String) -> Set<
        GraphTargetReference
    > {
        directTargetDependencies(path: path, name: name)
            .filter {
                switch $0.graphTarget.project.type {
                case .local:
                    return false
                case .external:
                    return true
                }
            }
    }

    public func allExternalTargets() -> Set<GraphTarget> {
        Set(
            graph.projects.flatMap { path, project -> [GraphTarget] in
                guard case .external = project.type else { return [] }
                return project.targets.values.map {
                    GraphTarget(path: path, target: $0, project: project)
                }
            }
        )
    }

    public func allOrphanExternalTargets() -> Set<GraphTarget> {
        let graphDependenciesWithExternalDependencies = Set(
            targetsWithExternalDependencies()
                .map { GraphDependency.target(name: $0.target.name, path: $0.project.path) }
        )

        let externalTargetSupportedPlatforms = externalTargetSupportedPlatforms()

        // A target reached through an `.optional` or `.none` edge is still built, so the targets it depends on are not orphans.
        let allTargetExternalDependendedUponTargets = filterDependencies(
            from: graphDependenciesWithExternalDependencies,
            lookingUpTargetsByIdentity: true
        )
        .compactMap { graphDependency -> GraphTarget? in
            if case let GraphDependency.target(name, path, _) = graphDependency {
                guard let project = graph.projects[path],
                      let target = project.targets[name]
                else {
                    return nil
                }
                let graphTarget = GraphTarget(path: path, target: target, project: project)

                if externalTargetSupportedPlatforms[graphTarget]?.isEmpty == false {
                    return graphTarget
                } else {
                    return nil
                }

            } else {
                return nil
            }
        }
        let allExternalTargets = allExternalTargets()
        return allExternalTargets.subtracting(allTargetExternalDependendedUponTargets)
    }

    public func allPrecompiledSwiftMacroExecutables(path: Path.AbsolutePath, name: String) -> Set<String> {
        if let cached = precompiledSwiftMacroExecutablesCache[.target(name: name, path: path)] {
            return cached
        } else {
            func precompiledMacroDependencies(_ graphDependency: GraphDependency) -> Set<
                Path.AbsolutePath
            > {
                Set(
                    dependencies[graphDependency, default: Set()]
                        .lazy
                        .compactMap {
                            if case let GraphDependency.macro(path) = $0 {
                                return path
                            } else {
                                return nil
                            }
                        }
                )
            }

            let precompiledMacroPluginExecutables = reachableDependencies(
                from: .target(name: name, path: path),
                cache: precompiledMacroDependenciesCache,
                test: { dependency in
                    switch dependency {
                    case .xcframework:
                        return !precompiledMacroDependencies(dependency).isEmpty
                    case .macro:
                        return true
                    case .bundle, .library, .framework, .sdk, .target, .packageProduct, .foreignBuildOutput:
                        return false
                    }
                },
                skip: { dependency in
                    switch dependency {
                    case .macro:
                        return true
                    case .bundle, .library, .framework, .sdk, .target, .packageProduct, .xcframework, .foreignBuildOutput:
                        return false
                    }
                }
            )
            .flatMap { dependency in
                switch dependency {
                case .xcframework:
                    return Array(precompiledMacroDependencies(dependency))
                case let .macro(path):
                    return [path]
                case .bundle, .library, .framework, .sdk, .target, .packageProduct, .foreignBuildOutput:
                    return []
                }
            }
            .map { "\($0.pathString)#\($0.basename.replacingOccurrences(of: ".macro", with: ""))" }

            let result = Set(precompiledMacroPluginExecutables)
            precompiledSwiftMacroExecutablesCache[.target(name: name, path: path)] = result
            return result
        }
    }

    // MARK: - Internal

    /// The method collects the dependencies that are selected by the provided test closure.
    /// The skip closure allows skipping the traversing of a specific dependendency branch.
    /// - Parameters:
    ///   - from: Dependency from which the traverse is done.
    ///   - test: If the closure returns true, the dependency is included.
    ///   - skip: If the closure returns true, the traversing logic doesn't traverse the dependencies from that dependency.
    func filterDependencies(
        from rootDependency: GraphDependency,
        test: (GraphDependency) -> Bool = { _ in true },
        skip: (GraphDependency) -> Bool = { _ in false }
    ) -> Set<GraphDependency> {
        filterDependencies(from: [rootDependency], test: test, skip: skip)
    }

    /// The method collects the dependencies that are selected by the provided test closure.
    /// The skip closure allows skipping the traversing of a specific dependendency branch.
    /// - Parameters:
    ///   - from: Dependencies from which the traverse is done.
    ///   - test: If the closure returns true, the dependency is included.
    ///   - skip: If the closure returns true, the traversing logic doesn't traverse the dependencies from that dependency.
    ///   - lookingUpTargetsByIdentity: Whether a target's dependencies are looked up by the target alone. The graph keys
    ///     them by the target with the default `.required` status, while an edge keeps the status its dependent declared,
    ///     so without this the traversal stops at a target reached through an `.optional` or `.none` edge.
    func filterDependencies(
        from rootDependencies: Set<GraphDependency>,
        test: (GraphDependency) -> Bool = { _ in true },
        skip: (GraphDependency) -> Bool = { _ in false },
        lookingUpTargetsByIdentity: Bool = false
    ) -> Set<GraphDependency> {
        var stack = Stack<GraphDependency>()

        stack.push(Array(rootDependencies))

        var visited = Set<GraphDependency>()
        var references = Set<GraphDependency>()

        while !stack.isEmpty {
            guard let node = stack.pop() else {
                continue
            }

            if visited.contains(node) {
                continue
            }

            visited.insert(node)

            if !rootDependencies.contains(node), test(node) {
                references.insert(node)
            }

            if !rootDependencies.contains(node), skip(node) {
                continue
            }

            let key: GraphDependency
            if lookingUpTargetsByIdentity, case let .target(name, path, _) = node {
                key = .target(name: name, path: path)
            } else {
                key = node
            }
            graph.dependencies[key]?.forEach { nodeDependency in
                if !visited.contains(nodeDependency) {
                    stack.push(nodeDependency)
                }
            }
        }
        return references
    }

    /// Recursively find platform filters within transitive dependencies
    /// - Parameters:
    ///   - rootDependency: dependency whose platform filters we need when depending on `transitiveDependency`
    ///   - transitiveDependency: target dependency
    /// - Returns: CombinationResult which represents a resolved condition or `.incompatible` based on traversing
    public func combinedCondition(
        to transitiveDependency: GraphDependency,
        from rootDependency: GraphDependency
    )
        -> PlatformCondition
        .CombinationResult
    {
        if graph.dependencyConditions.isEmpty {
            return .condition(nil)
        }

        let index = conditionIndex()
        let root = index.dependencies.numbers[rootDependency]
        let transitive = index.dependencies.numbers[transitiveDependency]
        let transitiveIsConditional = transitive.map { index.isConditional[$0] }
            ?? index.conditionalTargets.contains(transitiveDependency)
        if !transitiveIsConditional,
           !(root.map { index.isConditional[$0] } ?? index.conditionalTargets.contains(rootDependency))
        {
            return .condition(nil)
        }

        // A dependency that is not in the graph has no dependencies to traverse.
        guard let root else { return .incompatible }
        return combinedCondition(
            to: ConditionWalkTarget(
                number: transitive ?? -1,
                isConditional: transitiveIsConditional,
                xcframework: transitiveDependency.xcframeworkDependency
            ),
            from: root,
            index: index
        )
    }

    /// The dependency `combinedCondition(to:from:)` resolves conditions to, by number. Dependencies outside the graph get
    /// -1, which no edge points to.
    private struct ConditionWalkTarget {
        let number: Int
        let isConditional: Bool
        let xcframework: GraphDependency.XCFramework?
    }

    /// `combinedCondition(to:from:)` over dependency numbers. The walk visits every dependency below the root, so keying
    /// its edges and its memo by numbers instead of hashing `GraphDependency` values keeps the shared memo's critical
    /// sections short when targets are processed concurrently.
    private func combinedCondition(
        to transitive: ConditionWalkTarget,
        from root: Int,
        index: ConditionIndex
    ) -> PlatformCondition.CombinationResult {
        if !transitive.isConditional, !index.isConditional[root] {
            return .condition(nil)
        }

        let cacheKey = Self.edgeKey(root, transitive.number)
        if let cached = conditionCache[cacheKey] {
            return cached
        }

        let dependencies = index.dependencies.children[root]
        let result: PlatformCondition.CombinationResult
        let xcframework = transitive.xcframework
        let hasDirectDependency = dependencies.contains(transitive.number)
        let directCondition = index.conditions[cacheKey]

        // Signature normalization can coalesce direct and transitive XCFramework references.
        // Preserve direct-edge precedence for other dependency kinds.
        if hasDirectDependency, xcframework == nil || directCondition == nil {
            result = .condition(directCondition)
        } else {
            // Capture the filters that could be applied to intermediate dependencies
            // A --> (.ios) B --> C : C should have the .ios filter applied due to B
            //
            // Union the filters because multiple paths could lead to the same dependency (e.g. AVFoundation)
            //  A --> (.ios) B --> C
            //  A --> (.macos) D --> C
            // C should have `[.ios, .macos]` set for filters to satisfy both paths
            var filters = PlatformCondition.CombinationResult.incompatible
            for node in dependencies {
                let currentCondition = index.conditions[Self.edgeKey(root, node)]
                let filter: PlatformCondition.CombinationResult
                if node == transitive.number {
                    filter = .condition(currentCondition)
                } else if hasDirectDependency,
                          canDependencyLinkStaticProducts(dependency: index.dependencies.dependencies[node]),
                          index.dependencies.dependencies[node].isTarget || xcframework?.linking == .static
                {
                    // Dynamic linkers absorb static dependencies; source dynamic targets also link their own frameworks.
                    // Precompiled dynamic frameworks still propagate their dynamic dependencies to the consumer.
                    filter = .incompatible
                } else {
                    switch combinedCondition(to: transitive, from: node, index: index) {
                    case .incompatible:
                        filter = .incompatible
                    case let .condition(.some(condition)):
                        filter = condition.intersection(currentCondition)
                    case .condition:
                        filter = .condition(currentCondition)
                    }
                }
                filters = filters.combineWith(filter)
            }
            result = filters
        }

        conditionCache[cacheKey] = result
        return result
    }

    private static func edgeKey(_ from: Int, _ to: Int) -> Int {
        from << 32 | (to & 0xFFFF_FFFF)
    }

    /// The dependency index plus what `combinedCondition(to:from:)` reads for every dependency it visits, by number.
    /// It is built on first use: most traversers never resolve a condition, and finding the conditional targets walks
    /// the graph.
    private struct ConditionIndex {
        let dependencies: DependencyIndex
        let conditionalTargets: Set<GraphDependency>
        let isConditional: [Bool]
        let conditions: [Int: PlatformCondition]
    }

    private func conditionIndex() -> ConditionIndex {
        conditionIndexCache.mutate { cache in
            if let cache { return cache }
            let dependencies = dependencyIndex()
            let conditionalTargets = Self.computeConditionalTargets(graph: graph)
            var isConditional = [Bool](repeating: false, count: dependencies.dependencies.count)
            for dependency in conditionalTargets {
                if let number = dependencies.numbers[dependency] { isConditional[number] = true }
            }
            var conditions: [Int: PlatformCondition] = [:]
            for (edge, condition) in graph.dependencyConditions {
                guard let from = dependencies.numbers[edge.from], let to = dependencies.numbers[edge.to] else { continue }
                conditions[Self.edgeKey(from, to)] = condition
            }
            let index = ConditionIndex(
                dependencies: dependencies,
                conditionalTargets: conditionalTargets,
                isConditional: isConditional,
                conditions: conditions
            )
            cache = index
            return index
        }
    }

    public func externalTargetSupportedPlatforms() -> [GraphTarget: Set<Platform>] {
        let targetsWithExternalDependencies = targetsWithExternalDependencies()
        var platforms: [GraphTarget: Set<Platform>] = [:]

        func traverse(target: GraphTarget, parentPlatforms: Set<Platform>) {
            let dependencies = directTargetDependencies(path: target.path, name: target.target.name)

            for dependencyTargetReference in dependencies {
                var platformsToInsert: Set<Platform>?
                let dependencyTarget = dependencyTargetReference.graphTarget
                let inheritedPlatforms =
                    dependencyTarget.target.product == .macro
                        ? Set<Platform>([.macOS]) : parentPlatforms
                if let dependencyCondition = dependencyTargetReference.condition,
                   let platformIntersection = PlatformCondition.when(
                       target.target.dependencyPlatformFilters
                   )?
                   .intersection(dependencyCondition)
                {
                    switch platformIntersection {
                    case .incompatible:
                        break
                    case let .condition(condition):
                        if let condition {
                            let dependencyPlatforms = Set(
                                condition.platformFilters.map(\.platform)
                                    .filter { $0 != nil }
                                    .map { $0! }
                            )
                            .intersection(inheritedPlatforms)
                            platformsToInsert = dependencyPlatforms
                        }
                    }
                } else {
                    platformsToInsert = inheritedPlatforms.intersection(
                        dependencyTarget.target.supportedPlatforms
                    )
                }

                if let platformsToInsert {
                    var existingPlatforms = platforms[dependencyTarget, default: Set()]
                    let continueTraversing = !platformsToInsert.isSubset(of: existingPlatforms)
                    existingPlatforms.formUnion(platformsToInsert)
                    platforms[dependencyTarget] = existingPlatforms

                    if continueTraversing {
                        traverse(
                            target: dependencyTarget,
                            parentPlatforms: platforms[dependencyTarget, default: Set()]
                        )
                    }
                }
            }
        }

        for targetsWithExternalDependency in targetsWithExternalDependencies {
            traverse(
                target: targetsWithExternalDependency,
                parentPlatforms: targetsWithExternalDependency.target.supportedPlatforms
            )
        }
        return platforms
    }

    public func externalTargetSupportedDestinations() -> [GraphTarget: Set<Destination>] {
        externalTargetSupportedDestinations(including: [])
    }

    public func externalTargetSupportedDestinations(including additionalRoots: Set<GraphTarget>)
        -> [GraphTarget: Set<Destination>]
    {
        let targetsWithExternalDependencies = targetsWithExternalDependencies().union(additionalRoots)
        var destinations: [GraphTarget: Set<Destination>] = [:]

        func traverse(target: GraphTarget, parentDestinations: Set<Destination>) {
            let dependencies = directTargetDependencies(path: target.path, name: target.target.name)

            for dependencyTargetReference in dependencies {
                var destinationsToInsert: Set<Destination>?
                let dependencyTarget = dependencyTargetReference.graphTarget
                let inheritedDestinations: Set<Destination> =
                    dependencyTarget.target.product == .macro
                        ? Set<Destination>([.mac]) : parentDestinations
                if let dependencyCondition = dependencyTargetReference.condition,
                   let platformIntersection = PlatformCondition.when(
                       target.target.dependencyPlatformFilters
                   )?
                   .intersection(dependencyCondition)
                {
                    switch platformIntersection {
                    case .incompatible:
                        break
                    case let .condition(condition):
                        if let condition {
                            let allowedPlatformFilters = condition.platformFilters
                            let dependencyDestinations = inheritedDestinations.filter { destination in
                                allowedPlatformFilters.contains(destination.platformFilter)
                            }
                            destinationsToInsert = dependencyDestinations.intersection(
                                dependencyTarget.target.destinations
                            )
                        }
                    }
                } else {
                    destinationsToInsert = inheritedDestinations.intersection(
                        dependencyTarget.target.destinations
                    )
                }

                if let destinationsToInsert {
                    var existingDestinations = destinations[dependencyTarget, default: Set()]
                    let continueTraversing = !destinationsToInsert.isSubset(of: existingDestinations)
                    existingDestinations.formUnion(destinationsToInsert)
                    destinations[dependencyTarget] = existingDestinations

                    if continueTraversing {
                        traverse(
                            target: dependencyTarget,
                            parentDestinations: destinations[dependencyTarget, default: Set()]
                        )
                    }
                }
            }
        }

        for targetsWithExternalDependency in targetsWithExternalDependencies {
            traverse(
                target: targetsWithExternalDependency,
                parentDestinations: targetsWithExternalDependency.target.destinations
            )
        }
        return destinations
    }

    func allDependenciesSatisfy(
        from rootDependency: GraphDependency, meets: (GraphDependency) -> Bool
    ) -> Bool {
        var allSatisfy = true
        _ = filterDependencies(
            from: rootDependency,
            test: { dependency in
                if !meets(dependency) {
                    allSatisfy = false
                }
                return true
            }
        )
        return allSatisfy
    }

    /// Memoized because it is walked once per target by `linkableDependencies` and once per direct dynamic
    /// dependency by `transitiveStaticDependenciesOfDynamicFrameworkDependencies`. Those roots repeat heavily
    /// across a large graph, so without the cache the same subtree is re-walked thousands of times.
    func transitiveStaticDependencies(from dependency: GraphDependency) -> Set<GraphDependency> {
        reachableDependencies(
            from: dependency,
            cache: transitiveStaticDependenciesCache,
            test: isDependencyStatic,
            skip: { !self.isWalkedThroughByStaticLinking($0) }
        )
    }

    func isDependencyExternal(_ dependency: GraphDependency) -> Bool {
        guard let targetDependency = dependency.targetDependency,
              let project = graph.projects[targetDependency.path]
        else { return false }
        switch project.type {
        case .external:
            return true
        case .local:
            return false
        }
    }

    /// Whether a target's static linking reaches past `dependency`: `transitiveStaticDependencies` walks through it,
    /// and `targetsProcessingStaticXCFramework(at:)` walks back through it.
    private func isWalkedThroughByStaticLinking(_ dependency: GraphDependency) -> Bool {
        !(canDependencyLinkStaticProducts(dependency: dependency) || isDependencyPrecompiledMacro(dependency))
    }

    /// Whether a static target's "Static XCFramework Dependencies" phase reaches past `dependency`:
    /// `staticPrecompiledXCFrameworksDependencies` walks through it, and `targetsProcessingStaticXCFramework(at:)`
    /// walks back through it.
    private func isWalkedThroughByStaticXCFrameworkCopying(_ dependency: GraphDependency) -> Bool {
        dependency.isPrecompiled && !dependency.isDynamicPrecompiled && !isDependencyPrecompiledMacro(dependency)
    }

    private func isDependencyPrecompiledMacro(_ dependency: GraphDependency) -> Bool {
        switch dependency {
        case .macro:
            return true
        case .bundle, .framework, .xcframework, .library, .sdk, .target, .packageProduct, .foreignBuildOutput:
            return false
        }
    }

    func isDependencyPrecompiledLibrary(dependency: GraphDependency) -> Bool {
        switch dependency {
        case .macro: return false
        case .foreignBuildOutput: return true
        case .xcframework: return true
        case .framework: return true
        case .library: return true
        case .bundle: return true
        case .packageProduct: return false
        case .target: return false
        case .sdk: return false
        }
    }

    func isDependencyPrecompiledFramework(dependency: GraphDependency) -> Bool {
        switch dependency {
        case .macro: return false
        case .foreignBuildOutput: return true
        case .xcframework: return true
        case .framework: return true
        case .library: return false
        case .bundle: return false
        case .packageProduct: return false
        case .target: return false
        case .sdk: return false
        }
    }

    func isXCFrameworkMerged(dependency: GraphDependency, expectedMergedBinaries: Set<String>)
        -> Bool
    {
        guard case let .xcframework(xcframework) = dependency,
              let binaryName = xcframework.infoPlist.libraries.first?.binaryName,
              expectedMergedBinaries.contains(binaryName)
        else {
            return false
        }
        if !xcframework.mergeable {
            fatalError(
                "XCFramework \(binaryName) must be compiled with  -make_mergeable option enabled"
            )
        }
        return xcframework.mergeable
    }

    private func isDependencyDynamicNonMergeableTarget(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency) { !$0.mergeable }
    }

    private func isDependencyStaticTarget(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency, test: \.product.isStatic)
    }

    private func isDependencyStatic(dependency: GraphDependency) -> Bool {
        switch dependency {
        case .macro:
            return false
        case let .foreignBuildOutput(output):
            return output.linking == .static
        case let .xcframework(xcframework):
            return xcframework.linking == .static
        case let .framework(_, _, _, _, linking, _, _),
             let .library(_, _, linking, _, _):
            return linking == .static
        case .bundle: return false
        case .packageProduct: return false
        case let .target(name, path, _):
            guard let target = target(path: path, name: name) else { return false }
            if target.target.isAggregate { return false }
            return target.target.product.isStatic
        case .sdk: return false
        }
    }

    private func isDependencyDynamicLibrary(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency) { $0.product == .dynamicLibrary }
    }

    private func isDependencyFramework(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency) { $0.product == .framework }
    }

    private func isEmbeddableDependencyTarget(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency) {
            $0.product.isDynamic
        }
    }

    private func canDependencyEmbedBinaries(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency, test: canEmbedFrameworks)
    }

    private func canDependencyEmbedBundles(dependency: GraphDependency) -> Bool {
        testTarget(dependency: dependency, test: canEmbedBundles)
    }

    private func testTarget(dependency: GraphDependency, test: (_ target: Target) -> Bool) -> Bool {
        guard let target = target(from: dependency) else { return false }
        return test(target.target)
    }

    func canDependencyLinkStaticProducts(dependency: GraphDependency) -> Bool {
        switch dependency {
        case let .target(name, path, _):
            guard let target = target(path: path, name: name) else { return false }
            return target.target.canLinkStaticProducts()
        case let .foreignBuildOutput(output): return output.linking == .dynamic
        case let .xcframework(xcframework): return xcframework.linking == .dynamic
        case let .framework(_, _, _, _, linking, _, _): return linking == .dynamic
        case let .library(_, _, linking, _, _): return linking == .dynamic
        default:
            return false
        }
    }

    private func canDependencyEmbedAsPlugin(dependency: GraphDependency) -> Bool {
        guard case let GraphDependency.target(name, path, _) = dependency,
              let graphTarget = target(path: path, name: name)
        else { return false }
        return graphTarget.target.isEmbeddablePlugin() && !graphTarget.target.isGeneratedResourcesBundle
    }

    func unitTestHost(path: Path.AbsolutePath, name: String) -> GraphTarget? {
        directTargetDependencies(path: path, name: name)
            .first(where: { $0.target.product.canHostTests() })?.graphTarget
    }

    /// Login items are left out on purpose: like app extensions, the host application embeds the frameworks they link.
    func canEmbedFrameworks(target: Target) -> Bool {
        var validProducts: [Product] = [
            .app,
            .watch2App,
            .watch2AppContainer,
            .appClip,
            .unitTests,
            .uiTests,
            .watch2Extension,
            .systemExtension,
            .xpc,
        ]
        if target.supportedPlatforms == Set([.macOS]) {
            validProducts.append(.bundle)
        }
        return validProducts.contains(target.product)
    }

    func canEmbedBundles(target: Target) -> Bool {
        let validProducts: [Product] = [
            .app,
            .appExtension,
            .extensionKitExtension,
            .watch2App,
            .watch2AppContainer,
            .appClip,
            .unitTests,
            .uiTests,
            .watch2Extension,
            .systemExtension,
            .xpc,
            .loginItem,
        ]
        return validProducts.contains(target.product)
    }

    // swiftlint:disable:next function_body_length
    func dependencyReference(
        to toDependency: GraphDependency,
        from fromDependency: GraphDependency
    ) -> GraphDependencyReference? {
        guard case let .condition(condition) = combinedCondition(
            to: toDependency, from: fromDependency
        )
        else {
            return nil
        }

        switch toDependency {
        case let .macro(path):
            return .macro(path: path)
        case let .foreignBuildOutput(output):
            return .foreignBuildOutput(
                path: output.path,
                linking: output.linking,
                condition: condition
            )
        case let .framework(
            path, binaryPath, dsymPath, bcsymbolmapPaths, linking, architectures, status
        ):
            return .framework(
                path: path,
                binaryPath: binaryPath,
                dsymPath: dsymPath,
                bcsymbolmapPaths: bcsymbolmapPaths,
                linking: linking,
                architectures: architectures,
                product: (linking == .static) ? .staticFramework : .framework,
                status: status,
                condition: condition
            )
        case let .library(path, _, linking, architectures, _):
            return .library(
                path: path,
                linking: linking,
                architectures: architectures,
                product: (linking == .static) ? .staticLibrary : .dynamicLibrary,
                condition: condition
            )
        case let .bundle(path):
            return .bundle(path: path, condition: condition)
        case let .packageProduct(_, product, .runtimeEmbedded), let .packageProduct(_, product, .runtimeDynamicEmbedded):
            return .packageProduct(product: product, condition: condition)
        case .packageProduct:
            return nil
        case let .sdk(_, path, status, source):
            return .sdk(
                path: path,
                status: status,
                source: source,
                condition: condition
            )
        case let .target(name, path, status):
            guard let target = target(path: path, name: name) else { return nil }
            if target.target.isAggregate { return nil }
            return .product(
                target: target.target.name,
                productName: target.target.productNameWithExtension,
                status: status,
                condition: condition
            )
        case let .xcframework(xcframework):
            return .xcframework(
                path: xcframework.path,
                expectedSignature: xcframework.expectedSignature,
                infoPlist: xcframework.infoPlist,
                status: xcframework.status,
                condition: condition
            )
        }
    }

    private func isDependencyResourceBundle(dependency: GraphDependency) -> Bool {
        switch dependency {
        case .bundle:
            return true
        case let .target(name: name, path: path, _):
            return target(path: path, name: name)?.target.product == .bundle
        default:
            return false
        }
    }

    private func allTargets(excludingExternalTargets: Bool) -> Set<GraphTarget> {
        Set(
            projects.flatMap { projectPath, project -> [GraphTarget] in
                if excludingExternalTargets, case .external = project.type { return [] }
                return project.targets.values.map { target in
                    GraphTarget(path: projectPath, target: target, project: project)
                }
            }
        )
    }

    private func staticPrecompiledFrameworksDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> [GraphDependencyReference] {
        let precompiledStatic = graph.dependencies[.target(name: name, path: path), default: []]
            .filter { dependency in
                switch dependency {
                case let .framework(_, _, _, _, linking: linking, _, _):
                    return linking == .static
                case .xcframework, .library, .bundle, .packageProduct, .target, .sdk, .macro, .foreignBuildOutput:
                    return false
                }
            }

        let precompiledDependencies = filterDependencies(from: precompiledStatic)

        return precompiledStatic.union(precompiledDependencies)
            .compactMap { dependencyReference(to: $0, from: .target(name: name, path: path)) }
    }

    private func transitiveStaticDependenciesOfDynamicFrameworkDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> Set<GraphDependencyReference> {
        let targetGraphDependency = GraphDependency.target(name: name, path: path)

        let directDynamicDeps = graph.dependencies[targetGraphDependency, default: []]
            .filter(or(isDependencyDynamicLibrary, isDependencyFramework))

        let transitiveStaticDeps = directDynamicDeps.flatMap { dynamicDep in
            transitiveStaticDependencies(from: dynamicDep)
        }

        return Set(transitiveStaticDeps.compactMap {
            dependencyReference(to: $0, from: targetGraphDependency)
        })
    }

    private func staticPrecompiledXCFrameworksDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> [GraphDependencyReference] {
        let dependencies = filterDependencies(
            from: .target(name: name, path: path),
            test: { dependency in
                switch dependency {
                case let .xcframework(xcframework):
                    return xcframework.linking == .static
                case .framework, .library, .bundle, .packageProduct, .target, .sdk, .macro, .foreignBuildOutput:
                    return false
                }
            },
            skip: { !self.isWalkedThroughByStaticXCFrameworkCopying($0) }
        )
        return Set(dependencies)
            .compactMap { dependencyReference(to: $0, from: .target(name: name, path: path)) }
    }
}

// swiftlint:enable type_body_length

extension GraphDependency {
    fileprivate var xcframeworkDependency: GraphDependency.XCFramework? {
        if case let .xcframework(xcframework) = self { xcframework } else { nil }
    }

    private var isPrecompiledAndLinkable: Bool {
        if case .xcframework = self { true } else { isPrecompiledDynamicAndLinkable }
    }
}

extension Set<GraphDependencyReference> {
    /// Merges another set of references, preferring the stronger linking status (.required over .optional)
    /// when the same dependency appears with different statuses.
    fileprivate mutating func formUnionPreferringRequiredStatus(_ other: some Sequence<GraphDependencyReference>) {
        for newRef in other {
            if let existingRef = first(where: { $0.hasSamePath(as: newRef) }) {
                if newRef.linkingStatus == .required, existingRef.linkingStatus == .optional {
                    remove(existingRef)
                    insert(newRef)
                }
            } else {
                insert(newRef)
            }
        }
    }
}

extension GraphDependencyReference {
    fileprivate var linkingStatus: LinkingStatus? {
        switch self {
        case let .framework(_, _, _, _, _, _, _, status, _):
            return status
        case let .xcframework(_, _, _, status, _):
            return status
        case let .product(_, _, status, _):
            return status
        case let .sdk(_, status, _, _):
            return status
        case .library, .bundle, .macro, .packageProduct, .foreignBuildOutput:
            return nil
        }
    }

    fileprivate func hasSamePath(as other: GraphDependencyReference) -> Bool {
        switch (self, other) {
        case let (.xcframework(path1, _, _, _, _), .xcframework(path2, _, _, _, _)):
            return path1 == path2
        case let (.framework(path1, _, _, _, _, _, _, _, _), .framework(path2, _, _, _, _, _, _, _, _)):
            return path1 == path2
        default:
            return false
        }
    }
}

/// The framework search path inputs a target needs, without materializing a `GraphDependencyReference` for
/// every dependency reachable from it.
public struct PrecompiledSearchPathDependencies: Equatable, Sendable {
    /// Paths of the precompiled artifacts the target can see: xcframeworks, frameworks, libraries and
    /// foreign build outputs.
    public let precompiledPaths: Set<AbsolutePath>
    /// The `FRAMEWORK_SEARCH_PATHS` entries contributed by SDK dependencies.
    public let sdkSearchPaths: Set<String>

    public init(precompiledPaths: Set<AbsolutePath>, sdkSearchPaths: Set<String>) {
        self.precompiledPaths = precompiledPaths
        self.sdkSearchPaths = sdkSearchPaths
    }
}

extension GraphTraverser {
    /// The same search path inputs `searchablePathDependencies` carries, derived directly rather than by
    /// projecting a set of `GraphDependencyReference`.
    ///
    /// `searchablePathDependencies` builds one reference per reachable dependency per target, and its only
    /// consumers — the framework search paths mapper and the cached-modules debugger — immediately reduce
    /// those to artifact paths and SDK search paths. On a binary-cache-substituted graph that is hundreds of
    /// references per target that exist to be thrown away.
    ///
    /// This is an independent derivation of the same answer, so it is verified against the reference
    /// implementation by `PrecompiledSearchPathsDifferentialTests` rather than by construction.
    public func precompiledSearchPathDependencies(
        path: Path.AbsolutePath,
        name: String
    ) -> PrecompiledSearchPathDependencies {
        guard let target = target(path: path, name: name) else {
            return PrecompiledSearchPathDependencies(precompiledPaths: [], sdkSearchPaths: [])
        }
        let from = GraphDependency.target(name: name, path: path)

        var precompiledPaths: Set<AbsolutePath> = []
        var sdkSearchPaths: Set<String> = []

        // Mirrors `dependencyReference(to:from:)`'s condition filtering, which drops dependencies whose
        // combined platform condition is incompatible. For the kinds that carry a path that guard is the
        // only thing between the dependency and a reference, so checking it here is equivalent.
        func admit(_ dependency: GraphDependency) {
            guard case .condition = combinedCondition(to: dependency, from: from) else { return }
            switch dependency {
            case let .xcframework(xcframework):
                precompiledPaths.insert(xcframework.path)
            case let .framework(path, _, _, _, _, _, _):
                precompiledPaths.insert(path)
            case let .library(path, _, _, _, _):
                precompiledPaths.insert(path)
            case let .foreignBuildOutput(output):
                precompiledPaths.insert(output.path)
            case let .sdk(_, _, _, source):
                if let searchPath = source.frameworkSearchPath { sdkSearchPaths.insert(searchPath) }
            case .bundle, .macro, .packageProduct, .target:
                break
            }
        }

        let directDependencies = graph.dependencies[from, default: []]

        // Precompiled dynamic libraries and frameworks reachable through the target's precompiled dependencies.
        for dependency in precompiledDynamicLibrariesAndFrameworks(path: path, name: name) {
            admit(dependency)
        }

        // Directly declared SDKs, and only those: a directly declared precompiled artifact reaches the search
        // paths through the rules below, not by being declared. The App Clip SDK that `linkableDependencies`
        // synthesizes is deliberately not reproduced: it is a `.system` SDK, and only `.developer` SDKs carry
        // a framework search path.
        for dependency in directDependencies {
            if case .sdk = dependency { admit(dependency) }
        }

        if target.target.canLinkStaticProducts() {
            let transitiveStatics = transitiveStaticDependencies(from: from)
            for dependency in transitiveStatics {
                admit(dependency)
                // The SDKs and linkable precompiled artifacts hanging off each transitive static dependency.
                for child in graph.dependencies[dependency, default: []] {
                    switch child {
                    case .sdk:
                        admit(child)
                    default:
                        if child.isPrecompiled, child.isLinkable { admit(child) }
                    }
                }
            }
        }

        // Static precompiled frameworks declared directly, and everything reachable below them.
        let directStaticFrameworks = Set(
            directDependencies.filter { dependency in
                if case let .framework(_, _, _, _, linking, _, _) = dependency { linking == .static } else { false }
            }
        )
        if !directStaticFrameworks.isEmpty {
            for dependency in directStaticFrameworks {
                admit(dependency)
            }
            for dependency in filterDependencies(from: directStaticFrameworks) {
                admit(dependency)
            }
        }

        // The statics behind the target's directly declared dynamic library and framework targets.
        for dependency in directDependencies
            where isDependencyDynamicLibrary(dependency: dependency) || isDependencyFramework(dependency: dependency)
        {
            for transitive in transitiveStaticDependencies(from: dependency) {
                admit(transitive)
            }
        }

        // The static xcframeworks a dynamic xcframework absorbed, plus the SDKs they link.
        for dependency in staticXCFrameworksLinkedByDynamicXCFrameworkDependencies(path: path, name: name) {
            admit(dependency)
            for child in graph.dependencies[dependency, default: []] {
                if case .sdk = child { admit(child) }
            }
        }

        return PrecompiledSearchPathDependencies(
            precompiledPaths: precompiledPaths,
            sdkSearchPaths: sdkSearchPaths
        )
    }
}
